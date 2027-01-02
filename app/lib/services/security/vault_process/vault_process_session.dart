// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../vault_process.dart';

/// 打开一次性 `serve` 会话执行 [body]，**无论成功失败都正常收尾**。
///
/// 会话模式每次操作 spawn 一个 `serve` 会话（握手 → 命令 → `quit` 即退），
/// 凭据用后即弃不缓存。收尾统一放 finally：异常路径若漏掉 [close]，
/// 子进程会成为非预期退出（写 crash 标记并联动终止主进程，fail-closed），
/// 反而把「一次命令失败」升级成「整个应用被连带退出」。
Future<T> _withSession<T>(
  String dataDir,
  Future<T> Function(_VaultSession session) body, {
  String? password,
  String? recoveryCode,
}) async {
  final s = await _VaultSession.open(
    dataDir,
    password: password,
    recoveryCode: recoveryCode,
  );
  try {
    return await body(s);
  } finally {
    await s.close();
  }
}

/// 单个 serve 会话：握手完成后持有，命令经 stdin/stdout 行协议。
class _VaultSession {
  _VaultSession._(this._p, this._dataDir);

  final Process _p;
  final String _dataDir;
  final _LineReader _reader = _LineReader();
  bool _closed = false;

  /// spawn + 握手。失败时按退出路径记录标记（fail/crash）并抛 [VaultException]。
  /// 握手字段数/标签按 vault 模式（status 读取）构造：crypto/m2b → 3 字段
  /// （免密）；m1 → 第 4 字段 [password]；m2a → 第 4 字段 [password]
  /// （+device.key），或 [recoveryCode] 作第 4 字段 + `b64("rec")` 标签
  /// （第 5 字段）。凭据用后即弃不缓存。
  static Future<_VaultSession> open(
    String dataDir, {
    String? password,
    String? recoveryCode,
  }) async {
    final mode = await VaultProcess.mode(dataDir);
    final exe = await _spawnBinary();
    final h = _randomB64(32);
    final c = _randomB64(16);
    final handshake = _handshakeLine(
      mode,
      h,
      c,
      password: password,
      recoveryCode: recoveryCode,
    );
    final Process p;
    try {
      p = await Process.start(
        exe,
        ['serve', dataDir],
        environment: VaultProcess.sanitizedEnvironment(),
        includeParentEnvironment: false,
      ).timeout(_cmdTimeout);
    } on TimeoutException {
      Log.e('vault', 'vault serve start timeout (over ${_cmdTimeout.inSeconds}s)');
      throw VaultException(
        'vault 进程启动超时（超过 ${_cmdTimeout.inSeconds}s）',
        reason: VaultErrorReason.processStartTimeout,
      );
    } on ProcessException catch (e) {
      throw VaultException(
        'vault 进程启动失败：${e.message}',
        reason: VaultErrorReason.processStartFailed,
      );
    }
    final s = _VaultSession._(p, dataDir);
    // 宽松 UTF-8 解码（allowMalformed）：vault 侧已强制 UTF-8 输出，但若
    // 混入旧版/非 UTF-8 二进制（如 wine 下 GBK 错误消息），严格解码会抛错
    // 导致协议行丢失 → 握手超时 → fail-closed 崩溃（2026-08-15 修复实录）。
    // 宽松模式把非法字节替换为 U+FFFD，行结构（err/ok 前缀与错误码）不受影响。
    s._reader.attach(
      p.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter()),
    );
    // stderr 仅作日志（不解析协议）：按内容分级后并入统一日志。
    // 必须用宽松 UTF-8 且保持订阅：严格解码遇到非 UTF-8（wine/GBK 错误消息）
    // 会触发 onError 并取消订阅，管道无人排空 → 子进程写满后阻塞（握手超时）。
    p.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen((l) {
          final line = l.trimRight();
          if (line.isEmpty) return;
          Log.at(_vaultStderrLevel(line), 'vault', line);
        }, onError: (_) {});

    try {
      p.stdin.write(handshake);
      // 写/刷与读应答同属握手不可分割的一部分：子进程若不读 stdin，
      // flush 会在读超时开始前就永久挂住（长口令/恢复码尤其危险）。
      await p.stdin.flush().timeout(VaultProcess.handshakeTimeout);
      final line = await s._reader.next().timeout(
        VaultProcess.handshakeTimeout,
      );
      final parts = line.split(' ');
      if (parts.length < 4 || parts[0] != 'ok' || parts[1] != 'handshake') {
        // vault 主动拒绝（未初始化/血缘不符/NEED_RECOVERY 等）：预期失败路径
        final msg = parts.length >= 2 && parts[0] == 'err'
            ? parts.sublist(1).join(' ')
            : line;
        final code = await p.exitCode.timeout(_cmdTimeout, onTimeout: () => -1);
        await _record(dataDir, code, normal: code >= 0);
        throw _asException(msg);
      }
      final t = base64Decode(parts[2]);
      final mac = base64Decode(parts[3]);
      // 应答验证：HMAC-SHA256(H, C) 可自算比对（通道/存活确认）
      final expected = crypto.Hmac(
        crypto.sha256,
        base64Decode(h),
      ).convert(base64Decode(c)).bytes;
      if (!_eqBytes(mac, expected)) {
        p.kill(ProcessSignal.sigkill);
        await _record(dataDir, -1, normal: false);
        throw VaultException(
          'vault 握手应答校验失败',
          reason: VaultErrorReason.handshakeFailed,
        );
      }
      // 握手版本指纹（默认路径二进制校验，fail-closed）：
      // 应答第 5 字段 = 构建标记（BuildInfo.Marker）。默认路径解析的 vault
      // 必须是官方生产构建（PROD 标记）——TEST 标记/缺失 = 测试或已替换的
      // 二进制（携带 INSECURE_FILE_STORE 显式启动指令）→ 删除副本 + 拒绝
      // 解密 + versionFatal（UI 仅允许退出）。env 显式指定（测试/CI 信任
      // 边界）跳过校验，但标记存在性仍校验（防旧版协议误判）。
      final marker = parts.length >= 5 ? parts[4] : '';
      if (parts.length < 5 || marker.isEmpty) {
        await _handleVersionAnomaly(
          dataDir,
          p,
          VaultFatalReason.markerMissing,
          'handshake missing build marker',
        );
        throw VaultVersionException('vault 版本异常：应答缺少构建标记，已拒绝解密');
      }
      if (!_binaryFromEnv && !marker.startsWith(_prodMarker)) {
        await _handleVersionAnomaly(
          dataDir,
          p,
          VaultFatalReason.markerMismatch,
          'handshake marker mismatch: $marker',
        );
        throw VaultVersionException('vault 版本异常：检测到非官方构建标记 $marker，已删除副本并拒绝解密');
      }
      // 锚点校验（文件被替换 → 拒绝）
      await _verifyAnchor(dataDir, t);
      return s;
    } on TimeoutException {
      // 握手超时：vault 挂起/异常 → 非预期
      p.kill(ProcessSignal.sigkill);
      await _record(dataDir, -1, normal: false);
      throw VaultException(
        'vault 握手超时',
        reason: VaultErrorReason.handshakeFailed,
      );
    } catch (e) {
      // 其他失败（锚点不一致等主动拒绝 / 未知异常）：终止会话进程防泄漏。
      // - VaultException = vault 侧健康、主进程主动拒绝 → fail 标记（不联动）
      // - 其余 = 非预期 → crash 标记
      final refusal = e is VaultException;
      _killProcess(p);
      await _record(dataDir, refusal ? 1 : -1, normal: refusal);
      if (e is VaultException) rethrow;
      throw VaultException(
        'vault 握手失败：$e',
        reason: VaultErrorReason.handshakeFailed,
      );
    }
  }

  /// 按模式构造握手首行（含 `\n`）：
  ///   crypto / m2b → `handshake <H> <C>`（免密 3 字段）；
  ///   m1 → `handshake <H> <C> <b64口令>`（4 字段）；
  ///   m2a → `handshake <H> <C> <b64口令>`（4 字段，+device.key），或
  ///         恢复路径 `handshake <H> <C> <b64恢复码> <b64"rec">`（5 字段）。
  /// 缺凭据（m1/m2a 未传令牌）→ 抛 [VaultException]（清晰失败，不空握）。
  static String _handshakeLine(
    String? mode,
    String h,
    String c, {
    String? password,
    String? recoveryCode,
  }) {
    String? b64pw;
    if (password != null && password.isNotEmpty) {
      b64pw = base64Encode(utf8.encode(password));
    }
    switch (mode) {
      case 'm1':
        if (b64pw == null) {
          throw const VaultException(
            'm1 vault 解锁需要口令',
            reason: VaultErrorReason.passwordRequired,
          );
        }
        return 'handshake $h $c $b64pw\n';
      case 'm2a':
        if (recoveryCode != null && recoveryCode.isNotEmpty) {
          final code = base64Encode(utf8.encode(recoveryCode));
          final label = base64Encode(utf8.encode('rec'));
          return 'handshake $h $c $code $label\n';
        }
        if (b64pw == null) {
          throw const VaultException(
            'm2a vault 解锁需要口令或恢复码',
            reason: VaultErrorReason.passwordOrRecoveryRequired,
          );
        }
        return 'handshake $h $c $b64pw\n';
      default:
        // crypto（'C'）/ m2b：免密 3 字段（m2b 设备因子为 device.key）
        return 'handshake $h $c\n';
    }
  }

  /// 发送命令（[payloadLine] 为 set 的第二行明文负载）；返回响应载荷。
  /// vault `err` 响应 → 抛 [VaultException]（会话仍可继续/退出）。
  Future<String> send(String line, {String? payloadLine}) async {
    final w = _p.stdin;
    // 写/flush/读应答共用一个截止时刻：只给读加超时不够——子进程不读 stdin
    // 时 flush 会先永久挂住，超时定时器根本没机会启动。
    final resp = await (() async {
      w.write('$line\n');
      if (payloadLine != null) w.write('$payloadLine\n');
      await w.flush();
      return _reader.next();
    })().timeout(_cmdTimeout);
    if (resp.startsWith('err ')) {
      throw _asException(resp.substring(4));
    }
    return resp.startsWith('ok ') ? resp.substring(3) : resp;
  }

  /// 正常收尾：`quit` → 等退出 → 记录标记。重复调用幂等。
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    var normal = true;
    try {
      await send('quit').timeout(const Duration(seconds: 5));
    } catch (_) {
      // quit 无响应（vault 挂起/已死）→ 非预期
      normal = false;
    }
    if (!normal) _killProcess(_p);
    var code = -1;
    try {
      code = await _p.exitCode.timeout(
        const Duration(seconds: 5),
        onTimeout: () => -1,
      );
    } catch (_) {}
    await _record(_dataDir, code, normal: normal);
  }
}
