// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../vault_process.dart';

/// 一次有界执行的结果（`out` / `err` 已按宽松 UTF-8 解码）。
typedef _ExecResult = ({int code, String out, String err});

/// 尽力终止子进程：进程可能已退出，`kill` 抛出的异常一律忽略。
void _killProcess(Process p) {
  try {
    p.kill(ProcessSignal.sigkill);
  } catch (_) {}
}

/// 有界执行一次 vault 子进程：spawn（净化环境）→ 可选 stdin 首行 → 关 stdin
/// → stdout/stderr/exitCode 并发收尾 → 超时击杀 → 错误映射。
///
/// 为什么必须异步 + 有界（2026-10-14 全平台 CI 的 Ubuntu job 实录）：这些调用
/// 原先是 `Process.runSync(...)` —— **同步阻塞会冻死整个 isolate**，
/// `package:test` 的超时定时器根本没机会触发，表现就是「日志停住、几十分钟
/// 毫无输出」；生产侧同理，vault 子进程一旦不返回（例如 Linux Secret Service
/// 无响应），宿主 Dart isolate 会被一起冻死。
///
/// 这里用 `Process.start` 而非 `Process.run`：后者在 `.timeout` 后仍无法拿到
/// 子进程句柄，超时只能报错、不能击杀 → 挂死的 vault 会继续持有
/// `vault.lock` / 管道，后续调用排队同样挂住（启动期表现为级联未响应）。
///
/// 各调用点的**日志/异常文案、熔断与上抛策略**都是安全边界可观测语义，故由
/// 参数逐项表达而不是统一改写：[logLabel] / [errorLabel] 分别是日志与异常的超时/
/// 无响应前缀（版本探测的日志用「凭据模块版本探测」而异常用「vault 版本探测」），
/// [subject] 是拼进超时文案的主体（命令行或二进制路径），[spawnFailPrefix] 是
/// spawn 失败的异常前缀，[spawnFailLog] 是可选诊断日志，[commFailPrefix] 是
/// 收尾阶段非 [VaultException] 异常的前缀（null = 原样上抛），[tripBreaker]
/// 决定超时是否熔断。
///
/// 参数**不含凭据**（凭据只经 stdin 传输；[stdinLine] 为 stdin 首行明文负载）。
Future<_ExecResult> _execVault(
  String exe,
  List<String> args, {
  required Duration timeout,
  required String subject,
  required String logLabel,
  required String errorLabel,
  required String spawnFailPrefix,
  String? Function(ProcessException e)? spawnFailLog,
  String? commFailPrefix,
  bool tripBreaker = false,
  String? stdinLine,
}) async {
  String startTimeout(String label) =>
      '$label启动超时（超过 ${timeout.inSeconds}s）：$subject';
  String noResponse(String label) =>
      '$label无响应（超过 ${timeout.inSeconds}s）：$subject';

  final Process p;
  try {
    p = await Process.start(
      exe,
      args,
      environment: VaultProcess.sanitizedEnvironment(),
      includeParentEnvironment: false,
    ).timeout(timeout);
  } on TimeoutException {
    Log.e('vault', startTimeout(logLabel));
    if (tripBreaker) _tripVaultBreaker('$errorLabel启动超时');
    throw VaultException(
      startTimeout(errorLabel),
      reason: VaultErrorReason.processStartTimeout,
    );
  } on ProcessException catch (e) {
    final detail = spawnFailLog?.call(e);
    if (detail != null) Log.e('vault', detail);
    throw VaultException(
      '$spawnFailPrefix：${e.message}',
      reason: VaultErrorReason.processStartFailed,
    );
  }
  try {
    if (stdinLine != null) {
      p.stdin.write('$stdinLine\n');
      // 子进程不读 stdin 时 flush 会一直等管道可写；与握手同样必须限时。
      await p.stdin.flush().timeout(_stdinTimeout);
    }
    // 单命令不读 stdin：显式关闭，避免子进程等待 stdin EOF 而迟迟不退出。
    await p.stdin.close().timeout(_stdinTimeout);
    // stdout / stderr / exitCode 必须并发收尾：顺序 join 会在子进程向 stderr
    // 写满管道时互相等待（经典管道死锁），这里统一交给 Future.wait + 超时。
    final results = await Future.wait<Object?>([
      p.stdout.transform(const Utf8Decoder(allowMalformed: true)).join(),
      p.stderr.transform(const Utf8Decoder(allowMalformed: true)).join(),
      p.exitCode,
    ]).timeout(timeout);
    return (
      code: results[2] as int,
      out: results[0] as String,
      err: results[1] as String,
    );
  } on TimeoutException {
    _killProcess(p);
    Log.e('vault', noResponse(logLabel));
    if (tripBreaker) _tripVaultBreaker('$errorLabel无响应');
    throw VaultException(
      noResponse(errorLabel),
      reason: VaultErrorReason.processCommTimeout,
    );
  } catch (e) {
    _killProcess(p);
    if (commFailPrefix == null || e is VaultException) rethrow;
    throw VaultException(
      '$commFailPrefix：$e',
      reason: VaultErrorReason.processCommFailed,
    );
  }
}

/// 有界执行单命令 vault 进程（异步 + 超时 + 超时击杀），返回 `ok` 载荷。
/// 详细背景（为什么不能同步、为什么必须能击杀）见 [_execVault]；
/// 参数**不含凭据**（凭据只经 stdin 传输）。
Future<String> _runBounded(List<String> args, {String? stdinLine}) async {
  final r = await _execVault(
    await _spawnBinary(),
    args,
    timeout: _cmdTimeout,
    subject: args.join(' '),
    logLabel: 'vault 进程',
    errorLabel: 'vault 进程',
    spawnFailPrefix: 'vault 进程启动失败',
    commFailPrefix: 'vault 进程通信失败',
    tripBreaker: true,
    stdinLine: stdinLine,
  );
  return _parseSync(r.code, r.out, r.err);
}

/// 执行 `status <dataDir>` 并返回解析后的 JSON 载荷（失败抛 [VaultException]）。
Future<String> _statusPayload(String dataDir) =>
    _runBounded(['status', dataDir]);
