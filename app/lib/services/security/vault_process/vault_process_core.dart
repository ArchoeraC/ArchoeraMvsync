// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../vault_process.dart';

/// 是否允许 `ARCHOERA_VAULT_BIN` 覆盖 vault 二进制路径：仅 debug/test 构建
/// （`kDebugMode`，含 `flutter test`），或以 `--dart-define=ARCHOERA_ALLOW_VAULT_BIN=true`
/// 显式放宽（默认关闭）。release 构建**忽略**该环境变量，改走默认路径解析
/// （经 SEC-08 清单验签 + 生产标记 + 血缘校验），防攻击者用自选二进制接收明文口令。
bool get _allowEnvBin =>
    kDebugMode || const bool.fromEnvironment('ARCHOERA_ALLOW_VAULT_BIN');

const Duration _cmdTimeout = Duration(seconds: 15);

/// 启动版本探测（`--version`）的超时：正常应在毫秒级返回；杀软扫描、
/// 网络盘/慢盘或异常子进程可能让 exec/输出长时间不返回。该探测发生在
/// **首帧之前的启动路径上**，必须有界，不能用同步 Process.runSync 死等。
const Duration _probeTimeout = Duration(seconds: 5);

/// stdin 写入/flush 的超时：子进程若不读 stdin，管道写满后 flush 会永久
/// 阻塞。握手与单命令都在读响应前写 stdin，必须一并设上限。
const Duration _stdinTimeout = Duration(seconds: 5);

/// 启动校验失败后的重试退避：同一次启动里避免每个 vault 调用都重复探测、
/// 把界面拖成 N × 超时；到期后允许重新探测（瞬态故障可自愈）。
const Duration _prepareRetryDelay = Duration(seconds: 30);

/// 候选相对路径（bundle `native/` 平铺优先，dev 产物目录兜底）。
/// vault 为三端 Rust 版：dev 产物在 `core/vault-rs/build/`（`vault-rs/build.sh`）；
/// C# 版（`core/vault/`）已于 2026-10-12 删除。
const List<String> _candidates = [
  'native',
  'core/vault-rs/build',
  'vault-rs/build',
];

String? _binary;

/// 当前二进制是否来自显式 `ARCHOERA_VAULT_BIN`（测试/CI 信任边界）。
/// 默认路径解析的二进制须通过 [VaultProcess.versionFatal] 校验（PROD 标记）。
bool _binaryFromEnv = false;

String get _exeName =>
    Platform.isWindows ? 'archoera-vault.exe' : 'archoera-vault';

String _resolveBinary() {
  // Vector C：仅 debug/test 构建信任 `ARCHOERA_VAULT_BIN`（release 忽略，
  // 走默认路径解析 → 经 SEC-08 清单校验 + 生产标记 + 血缘校验）。
  final env = _allowEnvBin ? Platform.environment[VaultProcess.envBin] : null;
  if (env != null && env.isNotEmpty) {
    // 显式 ARCHOERA_VAULT_BIN（测试/CI/高级用户）：信任该二进制，不做
    // 生产标记校验——设置进程环境本身即需系统权限，生产路径绝不设置；
    // 但 SEC-08 清单校验仍适用：清单锚定可执行文件（非环境变量），
    // 不因 env 指定二进制而被劫持；无清单时开发态跳过。
    _binaryFromEnv = true;
    if (File(env).existsSync()) {
      final p = File(env).absolute.path;
      NativeIntegrity.verifyOrThrow(p);
      return p;
    }
    final inDir = File('$env/$_exeName');
    if (inDir.existsSync()) {
      final p = inDir.absolute.path;
      NativeIntegrity.verifyOrThrow(p);
      return p;
    }
  }
  _binaryFromEnv = false;
  String? found;
  var dir = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 8 && found == null; i++) {
    for (final rel in _candidates) {
      final cand = File('${dir.path}/$rel/$_exeName');
      if (cand.existsSync()) {
        found = cand.absolute.path;
        break;
      }
    }
    dir = dir.parent;
  }
  found ??= () {
    for (final rel in _candidates) {
      final cand = File('${Directory.current.path}/$rel/$_exeName');
      if (cand.existsSync()) return cand.absolute.path;
    }
    return null;
  }();
  if (found == null) {
    throw VaultException(
      '未找到 $_exeName（bundle/native 或 core/vault-rs/build）',
      reason: VaultErrorReason.notFound,
    );
  }
  // SEC-08：加载/执行（--version）前先校验原生完整性清单——签名存在则
  // fail-closed 验签 + 摘要，避免执行可能被篡改的 vault 字节。
  NativeIntegrity.verifyOrThrow(found);
  // 生产标记（PROD/TEST）探测是异步且带超时的（见 [_prepareVaultBinary]）：
  // 不能在这里用 `Process.runSync` —— 它会把首帧前的 Dart isolate 冻死，
  // 子进程 exec/输出一旦被外部因素拖住，整窗就是永久「未响应」。
  return found;
}

/// 生产标记校验（异步、有界；防「测试/被替换二进制混入发布包」攻击，fail-closed）：
/// 默认路径解析到的 vault 必须是官方生产构建（`--version` 输出 PROD 标记）。
/// 测试二进制（TEST 标记）或任何非官方产物 → 删除副本 + 拒绝服务 +
/// [versionFatal]（UI 全屏警告仅允许退出）——即使攻击者把预编译的测试
/// 二进制（含明文存储后门）替换进 bundle，应用也不会加载它。
/// 显式 `ARCHOERA_VAULT_BIN` 不校验（显式信任边界，仅测试/CI 使用）。
///
/// 与真实 vault 命令一样走异步 `Process.start` + 超时 + 超时击杀：`--version`
/// 本身不碰钥匙串/D-Bus，但 exec 可能被杀软、网络盘、系统负载或异常子进程
/// 拖住；把它放在首帧前的同步路径上就是「偶发启动未响应且无日志」的根因。
Future<void> _verifyProduction(String path) async {
  if (_verifiedBinary == path) return;
  // 版本探测不熔断（探测失败本身已有 30s 退避），且非 VaultException 原样上抛：
  // 探测阶段的异常属调用方（启动校验）降级范畴，不包装成「vault 进程通信失败」。
  final r = await _execVault(
    path,
    ['--version'],
    timeout: _probeTimeout,
    subject: path,
    logLabel: '凭据模块版本探测',
    errorLabel: 'vault 版本探测',
    spawnFailPrefix: 'vault 二进制无法执行',
    spawnFailLog: (e) => '凭据模块无法执行：$path（${e.message}）',
  );
  if (r.code != 0 || !r.out.contains(_prodMarker)) {
    // fail-closed：删除被替换副本 + 拒绝解密 + versionFatal（UI 全屏仅退出）
    _failVersion(
      VaultFatalReason.binaryReplaced,
      log:
          'vault binary verification failed at $path: '
          'not an official production build '
          '(exit=${r.code}, stderr=${r.err.trim()})',
      deletePath: path,
    );
    throw VaultVersionException(
      'vault 二进制校验失败：非官方生产产物（可能被替换或损坏），'
      '本地凭据可能已暴露。已删除异常副本并拒绝解密，请重新安装应用。',
    );
  }
  _verifiedBinary = path;
}

/// 启动校验（幂等、异步、有界）：解析二进制并确认其为官方 PROD 构建。
///
/// 失败不抛给调用方（返回 false），但会写日志并设置重试退避；调用方按「本
/// 次启动 vault 不可用」降级，**绝不阻塞首帧**。瞬态失败 30s 后允许重试。
Future<bool> _prepareVaultBinary() async {
  if (_retryBlocked()) return false;
  try {
    final path = VaultProcess.binary;
    // 显式 ARCHOERA_VAULT_BIN 是测试/CI 信任边界：不做 PROD 标记探测。
    if (_binaryFromEnv) return true;
    if (_verifiedBinary == path) return true;
    final sw = Stopwatch()..start();
    Log.i('vault', 'credential module startup check: $path --version');
    await _verifyProduction(path);
    _vaultRetryAfter = null;
    Log.i(
      'vault',
      'credential module startup check passed (${sw.elapsedMilliseconds}ms)',
    );
    return true;
  } on VaultVersionException {
    // _failVersion 已删除副本并置 versionFatal；UI 全屏仅允许退出。
    _vaultRetryAfter = DateTime.now().add(_prepareRetryDelay);
    return false;
  } catch (e) {
    _vaultRetryAfter = DateTime.now().add(_prepareRetryDelay);
    Log.w(
      'vault',
      'credential module startup check failed (degrading to unavailable for '
      'this start, retry allowed in ${_prepareRetryDelay.inSeconds}s): $e',
    );
    return false;
  }
}

/// 供 spawn 使用：确保启动校验已通过；未通过则快速失败（不再同步死等）。
Future<String> _spawnBinary() async {
  final ok = await _prepareVaultBinary();
  if (!ok) {
    throw const VaultException(
      '凭据保险库不可用（启动校验未通过）',
      reason: VaultErrorReason.unavailable,
    );
  }
  final path = _binary;
  if (path == null || (!_binaryFromEnv && _verifiedBinary != path)) {
    throw const VaultException(
      '凭据保险库二进制未通过启动校验',
      reason: VaultErrorReason.unavailable,
    );
  }
  return path;
}

/// 熔断：任一 vault 命令超时后，短时间内不再尝试，避免启动链路
/// （会话加载 → 流媒体预取 → MCP）逐项重复吃满超时，把「不可用」拖成分钟级。
void _tripVaultBreaker(String reason) {
  _vaultRetryAfter = DateTime.now().add(_prepareRetryDelay);
  Log.w(
    'vault',
    '$reason; not retrying credential module for ${_prepareRetryDelay.inSeconds}s',
  );
}

String? _verifiedBinary;
const String _prodMarker = 'ARCHOERA-VAULT-PROD';
DateTime? _vaultRetryAfter;

/// 是否处于启动校验失败后的退避窗口（窗口内不重复探测，避免 N × 超时）。
bool _retryBlocked() {
  final retry = _vaultRetryAfter;
  return retry != null && DateTime.now().isBefore(retry);
}

/// 按需追加 `--kdf-m/--kdf-t/--kdf-p`（三者仅当 [m]/[t]/[p] 全部提供时；
/// 缺省不追加 → vault 取自身默认档，保持既有行为）。
List<String> _kdfArgs(int? m, int? t, int? p) {
  if (m == null || t == null || p == null) return const [];
  return ['--kdf-m', '$m', '--kdf-t', '$t', '--kdf-p', '$p'];
}

/// 保存会话锚点 T（`vault.auth`）；写盘失败不阻断初始化
/// （后续会话将重新补建）。
Future<void> _saveAnchor(String dataDir, String payload) async {
  if (payload.isEmpty) return;
  try {
    SafeFile.writeAtomicString(_authFile(dataDir), payload);
  } catch (_) {}
}

// ── 内部 ─────────────────────────────────────────────────────────

String _authFile(String dataDir) => '$dataDir/vault.auth';
String _markerFile(String dataDir) => '$dataDir/vault.marker';

final Random _rng = Random.secure();

String _randomB64(int n) =>
    base64Encode(List<int>.generate(n, (_) => _rng.nextInt(256)));

bool _eqBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var d = 0;
  for (var i = 0; i < a.length; i++) {
    d |= a[i] ^ b[i];
  }
  return d == 0;
}

/// 会话退出记录：写标记 + 非预期（含沙箱被破坏 87）联动终止主进程。
Future<void> _record(String dataDir, int code, {required bool normal}) async {
  final String marker = VaultProcess.markerForExit(code, normal: normal);
  try {
    SafeFile.writeAtomicString(_markerFile(dataDir), marker);
  } catch (_) {}
  if (marker == VaultProcess.markerCrash) _abort(dataDir);
}

/// fail-closed：非预期退出 → 连带终止主进程（物理内存随系统回收）。
/// `ARCHOERA_VAULT_NO_ABORT=1`（测试/CI）或 `FLUTTER_TEST` 环境仅写标记不终止。
void _abort(String dataDir) {
  Log.f('vault', 'credential module exited abnormally, fail-closed terminating main process ($dataDir)');
  if (Platform.environment[VaultProcess.envNoAbort] == '1' ||
      Platform.environment.containsKey('FLUTTER_TEST')) {
    return;
  }
  exit(86);
}

String _parseSync(int code, String out, String err) {
  final line = out.trim();
  if (code != 0 || line.isEmpty || line.startsWith('err ')) {
    final msg = line.startsWith('err ')
        ? line.substring(4)
        : (line.isEmpty ? err.trim() : line);
    throw _asException(
      msg.isEmpty ? 'vault 进程异常退出（code=$code）' : msg,
      reason: msg.isEmpty ? VaultErrorReason.processExited : null,
    );
  }
  return line.startsWith('ok ') ? line.substring(3) : '';
}

/// 按消息内容分类异常（前缀错误码，v4 服务端分类）：
///   `NEED_RECOVERY` → [VaultNeedRecoveryException]（设备变更/熵损坏，有口令封装可恢复）
///   `SHARE_BACKEND_MISMATCH` → [VaultShareBackendMismatchException]（v4 指纹校验）
///   `SHARE_MISSING` → [VaultShareMissingException]（授权侧份额缺失）
///   `SHARE_MISMATCH` → [VaultShareMismatchException]（GCM 认证失败，份额/口令不配对）
///   其余 → [VaultException]。
VaultException _asException(String message, {VaultErrorReason? reason}) {
  if (message.startsWith('NEED_RECOVERY ')) {
    return VaultNeedRecoveryException(message);
  }
  if (message.startsWith('SHARE_BACKEND_MISMATCH ')) {
    return VaultShareBackendMismatchException(message);
  }
  if (message.startsWith('SHARE_MISSING ')) {
    return VaultShareMissingException(message);
  }
  if (message.startsWith('SHARE_MISMATCH ')) {
    return VaultShareMismatchException(message);
  }
  return VaultException(message, reason: reason);
}

/// 锚点校验/保存：首次（无本地文件）保存；已有 → 必须一致
/// （不一致 = vault 文件被替换 → 拒绝服务）。
///
/// 格式统一为 base64 字符串（与 [init] 的 `writeAsString(payload)` 一致）；
/// 兼容读取旧版本（早期 [writeAsBytes] 写入的 16 字节二进制锚点）——
/// UTF-8 解码随机二进制必然失败，须回退按原始字节比对，否则误判为
/// 文件损坏 → fail-closed 崩掉整个应用（2026-08-13 修复实录）。
Future<void> _verifyAnchor(String dataDir, List<int> t) async {
  final f = File(_authFile(dataDir));
  final kind = FileSystemEntity.typeSync(f.path, followLinks: false);
  if (kind == FileSystemEntityType.notFound) {
    SafeFile.writeAtomicString(f.path, base64Encode(t)); // 首次：建立锚点（TOFU 引导）
    return;
  }
  // 锚点文件必须是**普通文件**（allowSymlink:false）：被植入 FIFO / 符号链接 / 设备时
  // 直接 fail-closed —— 否则 `readAsBytesSync` 会阻塞（FIFO）或顺着链接读别处。
  final raw = SafeFile.readBytes(f.path, maxBytes: 4096, allowSymlink: false);
  if (raw == null) {
    throw VaultException(
      'vault 锚点文件异常（$kind）：拒绝服务',
      reason: VaultErrorReason.anchorInvalid,
    );
  }
  List<int>? saved;
  try {
    saved = base64Decode(String.fromCharCodes(raw).trim());
  } catch (_) {
    saved = raw; // 旧格式（二进制锚点）：按原始字节比对
  }
  if (!_eqBytes(saved, t)) {
    throw VaultException(
      'vault 锚点不一致：凭据库可能已被替换，拒绝服务',
      reason: VaultErrorReason.anchorMismatch,
    );
  }
}

/// 版本异常公共收尾（同步，fail-closed）：
/// 1) 删除异常 vault 二进制副本（防再次被加载/被滥用；[deletePath] 优先，
///    否则回退 [_binary]——`_verifyProduction` 在解析链中触发时 `_binary`
///    尚未赋值，必须显式传 [deletePath]；env 显式指定即测试/CI 信任边界，
///    不删——测试产物本就该在测试目录）；
/// 2) 失效二进制缓存：后续 [available]/[binary] 均失败（vault 不可用）；
/// 3) 置 [versionFatal]（结构化原因枚举）：UI 顶层据此显示「仅允许用户退出」页，
///    展示文案由 UI 层按枚举映射 l10n（本层只写技术日志，不承载展示文案）。
void _failVersion(
  VaultFatalReason reason, {
  required String log,
  String? deletePath,
}) {
  Log.e('vault', log);
  final target = deletePath ?? _binary;
  if (!_binaryFromEnv && target != null) {
    try {
      final f = File(target);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {
      Log.e('vault', 'delete abnormal vault copy failed, clean up manually: $target');
    }
  }
  _binary = null;
  _binaryFromEnv = false;
  _verifiedBinary = null;
  VaultProcess.versionFatal.value = reason;
}

/// 握手版本异常处理（fail-closed，[VaultVersionException] 触发）：
/// 进程终止、删除副本、失效缓存、[versionFatal] 置位（公共部分见 [_failVersion]），
/// 另写 fail 标记。进程终止与 fail 标记由调用方 catch 路径负责（VaultException 语义）。
Future<void> _handleVersionAnomaly(
  String dataDir,
  Process p,
  VaultFatalReason reason,
  String log,
) async {
  _failVersion(reason, log: log);
  _killProcess(p);
  try {
    await File(_markerFile(dataDir)).writeAsString(VaultProcess.markerFail);
  } catch (_) {}
}
