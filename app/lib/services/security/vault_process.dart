// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';

import '../log/log.dart';
import '../native_integrity.dart';
import '../../utils/safe_file.dart';

part 'vault_process/vault_process_errors.dart';
part 'vault_process/vault_process_io.dart';
part 'vault_process/vault_process_session.dart';
part 'vault_process/vault_process_core.dart';

/// 凭据保险库进程（`archoera-vault`，三端 Rust 静态可执行）封装。
///
/// 会话模式（credential-vault-plan §3.8）：每次操作 spawn `serve` 会话——
/// 血缘校验 → 握手（H/C 经 stdin，应答含锚点 T + HMAC）→ 命令 → `quit` 即退。
/// 崩溃联动（§3.7）：会话非预期退出（信号/挂起/EOF）→ 写 `crash` 标记并
/// 连带终止主进程（fail-closed）；正常结束写 `ok`，主动报错写 `fail`。
/// 下次启动经 [consumeCrashMarker] 读取显著警告（可跳转重置）。
///
/// 安全要点：
/// - 锚点 T（`$dataDir/vault.auth`）由 vault 首会话生成返回并本地保存；
///   后续会话校验一致——「仍是同一把 K 的 vault」（文件被替换 → 拒绝服务）；
/// - **握手版本指纹**：握手应答携带构建标记（`BuildInfo.Marker`），默认路径
///   解析的二进制必须为 PROD（[versionFatal] 校验）；测试/被替换二进制
///   （TEST 标记或无标记）→ 删除副本 + 拒绝解密 + [versionFatal]（仅允许退出）；
/// - 密文负载（[set]）经 stdin 第二行，绝不落 argv；
/// - 测试豁免：`ARCHOERA_VAULT_NO_ABORT=1` 时非预期退出只写标记不 abort
///   （CI/测试专用，生产绝不设置）。
class VaultProcess {
  VaultProcess._();

  static const String envBin = 'ARCHOERA_VAULT_BIN';
  static const String envNoAbort = 'ARCHOERA_VAULT_NO_ABORT';

  /// 加载器注入环境变量（spawn vault 前必须剔除）：
  /// Linux `LD_PRELOAD`/`LD_AUDIT` 可在动态装载时劫持 vault 的 `read`/握手
  /// 从而窃取 stdin 上的口令；macOS `DYLD_INSERT_LIBRARIES` 同理。
  /// `LD_LIBRARY_PATH` 常被合法使用，一并剔除以缩小库搜索面（同属加载路径操纵）。
  /// 其余环境（locale / OS 钥匙串后端 / D-Bus 地址等）必须保留。
  static const List<String> loaderInjectionVars = [
    'LD_PRELOAD',
    'LD_AUDIT',
    'LD_LIBRARY_PATH',
    'DYLD_INSERT_LIBRARIES',
    'DYLD_LIBRARY_PATH',
    'DYLD_FRAMEWORK_PATH',
  ];

  /// 构建 spawn vault 用的净化环境：`Platform.environment` 去掉
  /// [loaderInjectionVars]。spawn 时必须 **同时** 传
  /// `includeParentEnvironment: false`——Dart 默认把 `environment` 与父进程环境
  /// 合并，仅传净化表无法真正移除注入变量（父进程的 `LD_PRELOAD` 仍会被继承）。
  /// [from] 仅测试注入（默认取真实 [Platform.environment]）。
  @visibleForTesting
  static Map<String, String> sanitizedEnvironment([Map<String, String>? from]) {
    final env = Map<String, String>.of(from ?? Platform.environment);
    for (final key in loaderInjectionVars) {
      env.remove(key);
    }
    return env;
  }

  /// 「沙箱被蓄意破坏」专用退出码（与 vault 侧 `guard::SANDBOX_BREACH_EXIT` 对齐）：
  /// 可观测的蓄意破坏（加载器注入变量等）→ vault 自毁退出 87 → 本层与「异常退出」
  /// 同等对待（crash 标记 → [exit(86)] 连带主程序退出）。
  static const int sandboxBreachExit = 87;

  static const String markerOk = 'ok';
  static const String markerCrash = 'crash';
  static const String markerFail = 'fail';

  static const Duration handshakeTimeout = Duration(seconds: 10);

  /// 版本异常 fatal 状态（[VaultVersionException] 触发时置位）：
  /// 非空 = vault 二进制版本/标记异常，副本已删除、解密被拒——
  /// UI 应显示「仅允许用户退出」页（见 VaultVersionGate）。
  /// 值为结构化原因枚举，UI 按枚举映射 l10n 文案（不在 service 层硬编码展示文案）。
  static final ValueNotifier<VaultFatalReason?> versionFatal =
      ValueNotifier<VaultFatalReason?>(null);

  /// vault 二进制绝对路径（惰性解析；未命中抛 [VaultException]）。
  ///
  /// **这里只解析路径，不执行版本探测**：PROD 标记校验由 [prepare] 异步完成；
  /// 任何 spawn 入口都会先等待 [prepare]，避免 `--version` 的同步 exec 冻住
  /// 首帧（历史根因见 `_prepareVaultBinary` 文档）。
  static String get binary => _binary ??= _resolveBinary();

  /// vault 二进制是否可用（未构建/未随包分发/版本异常被删时为 false）。
  ///
  /// 启动校验失败后的 30s 退避期内返回 false（避免每次调用都重复探测超时）；
  /// 到期后允许重试。真正的 PROD 标记校验由 [prepare] 异步完成。
  static bool get available {
    final retry = _vaultRetryAfter;
    if (retry != null && DateTime.now().isBefore(retry)) return false;
    try {
      binary;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 启动校验（幂等、异步、有界）：解析 vault 二进制并确认官方 PROD 构建。
  ///
  /// **首帧前必须经本方法校验**（`main` 在加载会话存储前调用）：它把
  /// `--version` 从同步 `Process.runSync` 改为带超时的异步进程，失败只降级为
  /// 「本次启动 vault 不可用」，绝不冻死主 isolate。失败后 30s 内不再重试，
  /// 防止启动链路多个调用点重复吃超时。返回 false = 本次启动不可用。
  static Future<bool> prepare() => _prepareVaultBinary();

  // ── 生命周期（单命令，不涉凭据读取）────────────────────────────────

  /// 初始化 vault（LEGACY：crypto 传统单因子，推荐）——主密钥 K 整体存
  /// OS 安全存储（DPAPI/Keychain/libsecret），vault 文件不含密钥材料。
  /// 无份额配对、无口令、无设备熵，稳定性高于 2-of-2（不存在份额丢失
  /// 导致的凭据整体丢失）；安全性降为单点（OS 钥匙串被攻破 = 凭据全泄露）。
  /// 返回并保存会话锚点 T（`vault.auth`）。
  /// **LEGACY（`crypto`，依赖系统钥匙串）在*本机*是否真的可用**（切换前预检）。
  ///
  /// 判据只能是「真的建一次库」：`status` 不反映后端能力，而某些平台/环境直接拒绝
  /// （Linux 无 Secret Service 时 `init-crypto` 报 "Secret Service 后端在 V1 中未实现
  /// （请使用 file 后端）"）。因此在**临时目录**里跑一次 `init-crypto` + `destroy`：
  /// 不触碰现有容器，也不会把用户数据留在半初始化状态。
  ///
  /// 为什么必须预检而不能「失败再回滚」：`destroy` 会连**系统钥匙串里的份额**一并删除，
  /// 那是进程外的状态、无法快照恢复——切到 LEGACY 失败后旧方案也回不去了。
  static Future<bool> canInitCrypto() async {
    if (!available) return false;
    final tmp = Directory.systemTemp.createTempSync('archoera-vault-probe');
    try {
      await initCrypto(tmp.path);
      return true;
    } catch (_) {
      return false;
    } finally {
      try {
        destroy(tmp.path);
      } catch (_) {}
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    }
  }

  /// 是否**免密**方案——只有它们可以在「库缺失」时被**惰性自动初始化**。
  ///
  /// m1 / m2a / m2b 需要用户因子（口令 / `device.key` / 恢复码）：库缺失时**绝不能**
  /// 静默 auto-init 成单因子 `crypto`——那既是**安全降级**（用户选了双因子却得到单因子），
  /// 又会造成「pref 说 m2a、容器是 crypto」的不一致。此类方案交给 UI 的初始化/解锁门
  /// 提示用户显式选择并设置因子。
  static bool isPasswordlessScheme(String scheme) =>
      scheme == 'crypto' || scheme == 'file' || scheme == 'plain';

  /// 初始化后**自验证**：用刚设置的口令（m2b/crypto 传 null=免密）真实走一次解锁握手。
  ///
  /// **为什么必须有**：方案切换会先销毁旧库再初始化新方案；若新库初始化「成功」
  /// 但用户输入的口令与写入的因子不一致（臆造/输入法差异/交互流程异常），
  /// 就会出现「新库自己的口令打不开 + 旧库已销毁」＝丢库（真实事故 2026-10-14：
  /// m2a 切换后只能靠恢复码救）。自验证失败 → 调用方回滚快照，旧库原封不动。
  /// 凭据用后即弃，不缓存。
  static Future<void> verifyUnlock(String dataDir, {String? password}) async {
    final _VaultSession s;
    try {
      s = await _VaultSession.open(dataDir, password: password);
    } on VaultVersionException {
      rethrow; // 版本异常有独立 fatal 语义（删副本 + 仅可退出），不包装
    } catch (e) {
      throw VaultException('新库自验证失败：初始化写入的因子无法用刚输入的口令解锁（$e）；已回滚，旧库未动');
    }
    await s.close();
  }

  static Future<String> initCrypto(String dataDir) async {
    final r = await _runBounded(['init-crypto', dataDir]);
    final payload = _parseSync(
      r.exitCode,
      r.stdout as String,
      r.stderr as String,
    );
    if (payload.isNotEmpty) {
      try {
        SafeFile.writeAtomicString(_authFile(dataDir), payload);
      } catch (_) {
        // 锚点保存失败不阻断初始化（后续会话将重新补建）
      }
    }
    return payload;
  }

  /// 初始化 vault（文件密钥模式，LEGACY 兼容）：主密钥 K 整体落盘
  /// `$dataDir/secret.key`（0600 原子写；若需在初始化时指定 K，须走原生 CLI
  /// `archoera-vault init-file --key-stdin` 经 stdin 传入——**不再支持环境变量注入**，
  /// 原 `ARCHOERA_VAULT_SECRET_KEY` 已按 SEC-02 移除）——免 OS 钥匙串，供无 Secret
  /// Service 的 headless Linux / Docker 使用（经典的服务端加密形态）。
  /// **本地文件单点：密钥文件泄露 = 凭据全泄露（弱于 OS 存储），
  /// 选用即显式接受该降级。** 复用 crypto 单因子全部配套（握手/崩溃联动/
  /// 目录隔离/可销毁）。返回并保存会话锚点 T（`vault.auth`）。
  static Future<String> initFile(String dataDir) async {
    final r = await _runBounded(['init-file', dataDir]);
    final payload = _parseSync(
      r.exitCode,
      r.stdout as String,
      r.stderr as String,
    );
    if (payload.isNotEmpty) {
      try {
        SafeFile.writeAtomicString(_authFile(dataDir), payload);
      } catch (_) {
        // 锚点保存失败不阻断初始化（后续会话将重新补建）
      }
    }
    return payload;
  }

  /// 初始化 vault（'P' 明文模式，显式降级）：条目直接以明文写入
  /// `credentials.vault`，不创建/读取任何密钥，不使用 OS 钥匙串、device.key
  /// 或口令。仅由用户在设置页显式选择；调用方必须展示强警告。
  /// 返回并保存会话锚点 T（`vault.auth`）。
  static Future<String> initPlain(String dataDir) async {
    final payload = await _spawnCapture(['init-plain', dataDir]);
    await _saveAnchor(dataDir, payload);
    return payload;
  }

  /// 初始化 vault（'S' slots，m1 = 仅口令槽）：主密钥 K 由
  /// Argon2id(password) 派生的 KEK 封装在 vault 文件槽位表中（自包含，
  /// 无 OS 钥匙串依赖）；口令经 stdin 首行传递，绝不落 argv。
  /// 可选 [kdfM]/[kdfT]/[kdfP] 指定 Argon2id 强度（非密文，走 argv；
  /// 缺省由 vault 侧取默认档）。返回并保存会话锚点 T（`vault.auth`）。
  static Future<String> initM1(
    String dataDir,
    String password, {
    int? kdfM,
    int? kdfT,
    int? kdfP,
  }) async {
    final payload = await _spawnCapture([
      'init-m1',
      dataDir,
      ..._kdfArgs(kdfM, kdfT, kdfP),
    ], stdinLine: password);
    await _saveAnchor(dataDir, payload);
    return payload;
  }

  /// 初始化 vault（'S' slots，m2a = 口令+设备双因子槽 + 恢复槽）：
  /// 生成 `device.key`（0600）与 32B 恢复码；口令经 stdin 首行传递。
  /// 可选 [kdfM]/[kdfT]/[kdfP] 指定 Argon2id 强度（作用于口令+设备槽）。
  /// 返回会话锚点 T 与**仅此一次输出**的恢复码（调用方须提示用户妥善保存）。
  /// 同时保存锚点。
  static Future<VaultInitM2a> initM2a(
    String dataDir,
    String password, {
    int? kdfM,
    int? kdfT,
    int? kdfP,
  }) async {
    final payload = await _spawnCapture([
      'init-m2a',
      dataDir,
      ..._kdfArgs(kdfM, kdfT, kdfP),
    ], stdinLine: password);
    final sp = payload.indexOf(' ');
    final anchor = sp < 0 ? payload : payload.substring(0, sp);
    final recoveryCode = sp < 0 ? '' : payload.substring(sp + 1).trim();
    if (anchor.isEmpty || recoveryCode.isEmpty) {
      throw VaultException('m2a 初始化响应缺少锚点或恢复码');
    }
    await _saveAnchor(dataDir, anchor);
    return (anchor: anchor, recoveryCode: recoveryCode);
  }

  /// 初始化 vault（'S' slots，m2b = 仅设备槽）：生成 `device.key`（0600），
  /// 本机免密解锁（握手 3 字段）；返回并保存会话锚点 T（`vault.auth`）。
  static Future<String> initM2b(String dataDir) async {
    final payload = await _spawnCapture(['init-m2b', dataDir]);
    await _saveAnchor(dataDir, payload);
    return payload;
  }

  /// 重键口令承载槽的 Argon2id 强度（`set-kdf`，仅 m1/m2a）：以新参数重新
  /// 封装口令槽，**保持主密钥 K 与全部条目不变**（无数据丢失），原子写 + `.bak`。
  /// 口令经 stdin 首行传递，绝不落 argv；[password] 为当前解锁口令（m2a 设备
  /// 因子须可用，否则 vault 返回 `NEED_RECOVERY`）。
  /// 失败映射：`NEED_RECOVERY` / `SHARE_MISMATCH` / 不支持（crypto/file/m2b 的
  /// `err 该模式不支持更改 KDF`）经 [_asException] 归一为既有异常类型。
  static Future<void> setKdf(
    String dataDir, {
    required int m,
    required int t,
    required int p,
    String? password,
  }) async {
    await _spawnCapture([
      'set-kdf',
      dataDir,
      '--kdf-m',
      '$m',
      '--kdf-t',
      '$t',
      '--kdf-p',
      '$p',
    ], stdinLine: password ?? '');
  }

  /// 当前口令承载槽的 Argon2id 强度（仅 m1/m2a；status JSON 的 `kdf` 字段）。
  /// crypto/m2b（无口令 KDF）或未初始化返回 null。
  static Future<({int m, int t, int p})?> kdf(String dataDir) async {
    final r = await _runBounded(['status', dataDir]);
    final payload = _parseSync(
      r.exitCode,
      r.stdout as String,
      r.stderr as String,
    );
    final match = RegExp(r'"kdf":\{"m":(\d+),"t":(\d+),"p":(\d+)\}')
        .firstMatch(payload);
    if (match == null) return null;
    return (
      m: int.parse(match.group(1)!),
      t: int.parse(match.group(2)!),
      p: int.parse(match.group(3)!),
    );
  }

  /// 是否已初始化（解析 status JSON；未初始化时后续会话将被拒）。
  static Future<bool> isInitialized(String dataDir) async {
    final r = await _runBounded(['status', dataDir]);
    return _parseSync(
      r.exitCode,
      r.stdout as String,
      r.stderr as String,
    ).contains('"initialized":true');
  }

  /// 份额锚定模式：`crypto`（LEGACY 单因子：K 存 OS 安全存储或文件密钥库）|
  /// `m1`（slots 仅口令槽）| `m2a`（slots 口令+设备双因子 + 恢复槽）|
  /// `m2b`（slots 仅设备槽，本机免密）。
  /// **未初始化（`initialized:false`，无 mode 字段）返回 null**——具体加密
  /// 方案由 prefs 偏好兜底（[SecurityPrefs.credentialScheme]，默认 crypto）；
  /// 仅 status 异常/二进制缺失（解析抛 [VaultException]）同样由调用方兜底为 null。
  static Future<String?> mode(String dataDir) async {
    final r = await _runBounded(['status', dataDir]);
    final payload = _parseSync(
      r.exitCode,
      r.stdout as String,
      r.stderr as String,
    );
    final mode = RegExp(r'"mode":"(\w+)"').firstMatch(payload)?.group(1);
    if (mode != null) return mode;
    // 未初始化（无 mode 字段）→ null（不虚构默认：默认方案由 prefs 决定）
    return null;
  }

  /// 份额后端（v4 指纹，status JSON `"backend"`）：`file`=文件密钥模式 /
  /// `dpapi`/`keychain`/`libsecret`=OS 安全存储 / `none`=slots 自包含。
  /// crypto 模式由本字段区分「OS 存储」与「文件密钥」两种实现；未初始化返回 null。
  static Future<String?> backend(String dataDir) async {
    final r = await _runBounded(['status', dataDir]);
    final payload = _parseSync(
      r.exitCode,
      r.stdout as String,
      r.stderr as String,
    );
    return RegExp(r'"backend":"(\w+)"').firstMatch(payload)?.group(1);
  }

  /// 全量销毁：删授权侧份额 + vault 文件 + 本地锚点/标记（密文不可恢复）。
  static Future<void> destroy(String dataDir) async {
    final r = await _runBounded(['destroy', dataDir]);
    _parseSync(r.exitCode, r.stdout as String, r.stderr as String);
    for (final f in [_authFile(dataDir), _markerFile(dataDir)]) {
      try {
        final file = File(f);
        if (file.existsSync()) file.deleteSync();
      } catch (_) {}
    }
  }

  // ── 凭据命令（会话模式）───────────────────────────────────────────

  /// 读取凭据明文（base64 载荷；无条目返回 null）。
  /// m1/m2a 须传 [password]；m2a 设备因子缺失（NEED_RECOVERY）时改传
  /// [recoveryCode]；crypto/m2b 两者皆无需。
  static Future<String?> get(
    String dataDir,
    String uid, {
    String? password,
    String? recoveryCode,
  }) async {
    final s = await _VaultSession.open(
      dataDir,
      password: password,
      recoveryCode: recoveryCode,
    );
    try {
      final payload = await s.send('get $uid');
      return payload == 'null' ? null : payload;
    } finally {
      await s.close();
    }
  }

  /// 写入凭据（明文 [plaintext] 经 stdin 传递，不落 argv）。
  /// m1/m2a 须传 [password]；m2a 恢复路径传 [recoveryCode]。
  static Future<void> set(
    String dataDir,
    String uid,
    String plaintext, {
    String? password,
    String? recoveryCode,
  }) async {
    final s = await _VaultSession.open(
      dataDir,
      password: password,
      recoveryCode: recoveryCode,
    );
    try {
      await s.send(
        'set $uid',
        payloadLine: base64Encode(utf8.encode(plaintext)),
      );
    } finally {
      await s.close();
    }
  }

  /// 删除单条凭据。m1/m2a 须传 [password]；m2a 恢复路径传 [recoveryCode]。
  static Future<void> delete(
    String dataDir,
    String uid, {
    String? password,
    String? recoveryCode,
  }) async {
    final s = await _VaultSession.open(
      dataDir,
      password: password,
      recoveryCode: recoveryCode,
    );
    try {
      await s.send('delete $uid');
    } finally {
      await s.close();
    }
  }

  // ── 崩溃联动标记（§3.7）───────────────────────────────────────────

  /// 读取并消费退出标记：上次会话异常退出（crash）返回 true（启动显著警告用）。
  /// 读取即删除（一次性消费，避免每次启动重复提示）。
  static bool consumeCrashMarker(String dataDir) {
    try {
      final f = File(_markerFile(dataDir));
      // 非普通文件（被植入 FIFO / 符号链接）→ 视为无标记并忽略：绝不能让读取阻塞界面。
      // 长度上限 64 B（标记词）顺带防超大文件。
      final marker = SafeFile.readString(
        f.path,
        maxBytes: 64,
        allowSymlink: false,
      );
      if (marker == null) return false;
      f.deleteSync();
      return marker == markerCrash;
    } catch (_) {
      return false;
    }
  }

  /// 退出码 → 标记判定（纯函数，便于单测；[VaultProcess] 语义见 [_record]）。
  @visibleForTesting
  static String markerForExit(int code, {required bool normal}) {
    if (!normal || code < 0 || code == sandboxBreachExit) {
      // 非预期：信号终止 / 挂起 / 无响应 EOF / **沙箱被蓄意破坏（87）**
      return markerCrash;
    }
    if (code == 0) return markerOk;
    return markerFail; // vault 主动报错退出（如解锁失败），不联动
  }
}
