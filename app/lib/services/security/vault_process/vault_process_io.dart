// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../vault_process.dart';

/// stdout 行缓冲 reader（支持并发 next 请求；超时由调用方 timeout 施加）。
class _LineReader {
  final List<String> _buffer = [];
  final List<Completer<String>> _waiters = [];
  StreamSubscription<String>? _sub; // ignore: unused_field —— 持有订阅引用防流被回收
  bool _done = false;

  void attach(Stream<String> lines) {
    _sub = lines.listen(
      _onData,
      onError: (Object e, StackTrace s) => _finish(StateError('vault stdout 出错：$e')),
      onDone: () => _finish(StateError('vault stdout 已关闭（EOF）')),
    );
  }

  /// 流结束即唤醒所有等待者：否则无应答命令要干等到外层超时（15s），
  /// 期间会话/子进程已经死亡，属于无意义的挂起。
  void _finish(Object error) {
    if (_done) return;
    _done = true;
    final waiters = List<Completer<String>>.of(_waiters);
    _waiters.clear();
    for (final c in waiters) {
      c.completeError(error);
    }
  }

  void _onData(String line) {
    if (_waiters.isNotEmpty) {
      _waiters.removeAt(0).complete(line);
    } else {
      _buffer.add(line);
    }
  }

  Future<String> next() {
    if (_buffer.isNotEmpty) return Future.value(_buffer.removeAt(0));
    if (_done) return Future.error(StateError('vault stdout 已关闭（EOF）'));
    final c = Completer<String>();
    _waiters.add(c);
    return c.future;
  }
}

/// vault 子进程 stderr 行的级别推断（无结构化级别，按关键字粗分）：
/// vault 作为独立进程无法共享进程内 sink，故由 Dart 侧转发并并入统一日志。
LogLevel _vaultStderrLevel(String line) {
  final l = line.toLowerCase();
  if (l.contains('error') ||
      l.contains('fail') ||
      line.contains('错误') ||
      line.contains('失败') ||
      line.contains('异常')) {
    return LogLevel.error;
  }
  if (l.contains('warn') || line.contains('警告')) return LogLevel.warn;
  return LogLevel.debug;
}
