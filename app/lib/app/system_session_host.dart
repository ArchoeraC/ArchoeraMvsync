// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 系统会话结束（关机 / 重启 / 注销）宿主。
///
/// 背景：窗口关闭请求（标题栏 × / 托盘「退出」）是**用户主动操作**，按
/// 「关闭应用时」偏好处理（后台常驻 / 退出 / 询问）。系统关机或注销则不同
/// ——此时用户已经在结束会话，应用再弹「关闭到后台还是退出」既打断关机，
/// 也会让系统等待超时。故这里单独订阅原生会话结束事件，直接走统一退出：
/// 保存播放现场 → flush 凭据队列 → 平台桥接收尾 → exit(0)。
///
/// 事件边界（见 `archoera_platform.h` 的 `APL_EVENT_SESSION_END`）：
/// - Linux：logind PrepareForShutdown(true) / SIGTERM·SIGHUP·SIGINT；
/// - Windows：WM_ENDSESSION(wParam=TRUE)（WM_QUERYENDSESSION 只回 TRUE，会话被
///   其它应用/用户取消时不产生该事件）；
/// - macOS：NSWorkspaceWillPowerOffNotification。
/// **休眠 / 待机 / 锁屏 / 熄屏不产生该事件**，仍由节能服务降频处理。
library;

import 'dart:async';
import 'dart:io' show exit;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/l10n.dart';
import '../services/log/log.dart';
import '../services/platform/platform_bindings.dart' show AplSessionEndEvent;
import '../services/platform/platform_capabilities.dart';
import '../stores/app_prefs.dart';
import 'app_quit.dart';
import 'shutdown_countdown.dart';

class SystemSessionHost extends ConsumerStatefulWidget {
  const SystemSessionHost({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<SystemSessionHost> createState() => _SystemSessionHostState();
}

class _SystemSessionHostState extends ConsumerState<SystemSessionHost> {
  StreamSubscription<AplSessionEndEvent>? _sub;

  /// 防止同一会话结束在多条来源上重复进入退出流程（Linux 的 logind 通知与
  /// TERM/HUP/INT 信号、macOS 的多路通知都可能各投递一次）。
  bool _quitting = false;

  /// 关机/注销倒计时剩余秒数（null = 不在倒计时）。
  int? _countdownSeconds;

  /// 倒计时结束信号：[_showExitCountdown] 等它，退出流程据此继续。
  Completer<void>? _countdownDone;

  @override
  void initState() {
    super.initState();
    _sub = ref
        .read(platformCapabilitiesProvider)
        .sessionEndEvents
        .listen((_) => unawaited(_onSessionEnd()));
  }

  Future<void> _onSessionEnd() async {
    if (_quitting) return;
    _quitting = true;
    // 提示秒数只在系统结束会话时生效；0 = 不提示，保存后直接退出。
    final seconds = ref.read(appPrefsProvider).shutdownNoticeSeconds;
    Log.i(
      'lifecycle',
      'received system shutdown/logout signal (notice: ${seconds}s), '
      'saving state then quitting',
    );
    try {
      await quitApplication(
        ref,
        reason: 'system shutdown/logout',
        // 倒计时排在落盘/桥接收尾之后：提示期间数据已经安全，等待不会伤到保存。
        beforeExit: seconds > 0 ? () => _showExitCountdown(seconds) : null,
      );
    } catch (e, st) {
      // 落盘/桥接收尾失败也不能把进程留在关机流程里：系统随后会 SIGKILL，
      // 这里主动结束，至少保证不再弹窗阻塞关机。
      Log.e('lifecycle', 'session end quit failed, forcing exit: $e\n$st');
      exit(0);
    }
  }

  /// 展示「即将退出」倒计时，等它走完再返回（提示只告知，不提供取消）。
  Future<void> _showExitCountdown(int seconds) {
    if (!mounted) return Future<void>.value();
    final done = Completer<void>();
    _countdownDone = done;
    setState(() => _countdownSeconds = seconds);
    return done.future;
  }

  void _onCountdownFinished() {
    if (mounted) setState(() => _countdownSeconds = null);
    final done = _countdownDone;
    _countdownDone = null;
    if (done != null && !done.isCompleted) done.complete();
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    _sub = null;
    // 卸载时不能让退出流程一直等一个再也不会结束的倒计时。
    final done = _countdownDone;
    _countdownDone = null;
    if (done != null && !done.isCompleted) done.complete();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final countdown = _countdownSeconds;
    if (countdown == null) return widget.child;
    final l10n = ref.watch(l10nProvider);
    return Stack(
      children: [
        widget.child,
        Positioned.fill(
          child: ShutdownCountdownBanner(
            seconds: countdown,
            label: (remaining) =>
                l10n.shutdownNoticeCountdown(seconds: remaining),
            onDone: _onCountdownFinished,
          ),
        ),
      ],
    );
  }
}
