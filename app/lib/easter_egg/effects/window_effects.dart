part of '../easter_egg.dart';

// ── 窗口类彩蛋（经 SystemWindow 原生桥接；失败静默忽略）──────────────

/// 取窗口控制句柄：优先 Riverpod 容器（与主应用共用同一单例），
/// 无容器场景（纯 UI 彩蛋 / 测试）退回进程级单例。
SystemWindow _systemWindow(EasterEggContext ctx) =>
    ctx.ref?.read(platformCapabilitiesProvider).window ??
    PlatformCapabilities.instance().window;

/// #1 系统「未响应」：永久阻塞 UI isolate（不进事件循环），桌面会把窗口标记
/// 为「未响应」；唯一出路是强制结束进程（与警告文案一致）。
///
/// 说明：此处用 `sleep` 阻塞而非忙等——同样冻住事件循环/渲染，但不吃满 CPU。
/// 音频引擎跑在原生线程，界面卡死后音乐仍会继续播放。
Future<void> _notResponding(EasterEggContext ctx) async {
  if (kEasterEggSafeMode) {
    Log.w('easter-egg', 'not_responding skipped (safe mode)');
    return;
  }
  Log.w('easter-egg', 'not_responding: UI will hang forever (must kill the process to exit)');
  // ignore: literal_only_boolean_expressions
  while (true) {
    sleep(const Duration(seconds: 30));
  }
}

/// #2 「最小化且不可还原」（限时）：最小化后监听「还原」事件并立刻再最小化；
/// [kMinimizeTrapDuration] 结束后释放并还原窗口。（唯一会恢复的彩蛋）
const Duration kMinimizeTrapDuration = Duration(seconds: 6);

Future<void> _minimizeTrap(EasterEggContext ctx) async {
  final window = _systemWindow(ctx);
  StreamSubscription<SystemWindowState>? sub;
  final eventsOn = await window.setEvents(true);
  try {
    if (eventsOn) {
      sub = window.state.listen((state) {
        // 还原在桥接状态里表现为 minimized=false：限时窗口内立刻再最小化。
        if (!state.minimized) window.minimize();
      });
    }
    window.minimize();
    await Future<void>.delayed(kMinimizeTrapDuration);
  } catch (_) {
    // 无窗口系统：忽略
  } finally {
    await sub?.cancel();
    if (eventsOn) await window.setEvents(false);
    window.restore();
    window.activate();
  }
}

/// 探测「程序能否移动自身窗口」：Wayland 合成器下客户端不被允许。
Future<bool> _windowMoveSupported(EasterEggContext ctx) async {
  final window = _systemWindow(ctx);
  final p0 = window.position;
  if (p0 == null) return false;
  if (!window.setPosition(p0.x + 1, p0.y + 1)) return false;
  final p1 = window.position;
  if (p1 == null) return false;
  final ok = p1.x != p0.x || p1.y != p0.y;
  if (ok) window.setPosition(p0.x, p0.y);
  return ok;
}

/// #6 所有组件躲避鼠标：开启全局开关，装了 MouseDodge 的组件（按钮 / 条目 /
/// 图标按钮等）会朝远离指针的方向累积位移且不还原。永久生效。
Future<void> _fleeMouse(EasterEggContext ctx) async {
  easterEggDodge.value = true;
}

/// #8 在桌面内滚动：能移窗时窗口沿曲线滚动，Wayland 下退化为界面内容滚动。
/// 永久生效（持续滚动，不还原）。
Future<void> _desktopScroll(EasterEggContext ctx) async {
  final native = await _windowMoveSupported(ctx);
  const frame = Duration(milliseconds: 50);

  if (native) {
    final window = _systemWindow(ctx);
    final original = window.position;
    if (original == null) return;
    var t = 0.0;
    while (true) {
      t += 0.16;
      final ok = window.setPosition(
        (original.x + 460 * math.sin(t)).round(),
        (original.y + 300 * math.sin(t * 1.7 + 1.1)).round(),
      );
      if (!ok) return;
      await Future<void>.delayed(frame);
    }
  }

  // Wayland 回退：滚动界面内容（窗口本身动不了）。
  final ref = ctx.ref;
  if (ref == null) return;
  final notifier = ref.read(easterEggVisualProvider.notifier);
  var t = 0.0;
  while (true) {
    t += 0.14;
    notifier.setContentShift(
      Offset(220 * math.sin(t), 150 * math.cos(t * 1.3)),
    );
    await Future<void>.delayed(frame);
  }
}
