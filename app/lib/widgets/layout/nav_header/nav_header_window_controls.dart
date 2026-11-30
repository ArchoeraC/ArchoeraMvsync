// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../nav_header.dart';

// ── 无边框窗口按钮：右上角自动隐藏（可选，默认关）──────────────
/// 按钮组（含分隔线与间距）占位宽度，菜单右移时按此值平移。
/// = 6 + 1(分隔线) + 6 + 3×36(圆按钮) + 2×2(按钮间距)。
const double _windowControlsSlotWidth = 125;

/// 右上角唤出热区宽度 / 高度：覆盖顶栏顶部一条窄边（含手势条）。
/// 高度略高于头像顶边（约 15px），悬停时即可唤出；下滑手势的判定范围
/// 与热区一致，因此不依赖光标精确定位。
const double _windowControlsTriggerWidth = 180;
const double _windowControlsTriggerHeight = 20;

/// 手势唤醒条（类似手机底部 Home 指示条）：尺寸与距顶距离。
const double _windowControlsLineWidth = 42;
const double _windowControlsLineHeight = 4;
const double _windowControlsLineTop = 6;

/// 下滑多少像素视为「唤出」手势。
const double _windowControlsDragReveal = 10;

/// 手势唤出后的停留时长：留出移向按钮并点击的时间。
const Duration _windowControlsGestureHold = Duration(milliseconds: 2400);

/// 无边框窗口按钮的悬停 / 下滑唤出状态（由 [_NavHeaderState] 混入）。
mixin _NavHeaderWindowControls on State<NavHeader> {
  /// 指针在右上角时是否显示（仅自动隐藏开启时生效）。
  bool _windowControlsShown = false;

  /// 下滑手势累计距离（达到阈值后唤出并清零）。
  double _windowControlsDragAccum = 0;

  /// 指针离开按钮 / 热区后的延迟隐藏计时器（留出从热区移到按钮的时间）。
  Timer? _windowControlsHideTimer;

  /// 指针进入右上角热区 / 按钮组：立即显示窗口按钮。
  ///
  /// [hold] 非空时（下滑手势唤出）显示后额外保留该时长，给用户移向按钮
  /// 并点击的时间；悬停唤出不传（指针离开后再按常规延迟收回）。
  void _showWindowControls({Duration? hold}) {
    _windowControlsHideTimer?.cancel();
    if (!_windowControlsShown) {
      setState(() => _windowControlsShown = true);
    }
    if (hold != null) _scheduleHideWindowControls(delay: hold);
  }

  /// 指针离开后延迟隐藏：留出从顶部热区移到按钮上的时间，
  /// 避免刚显示就因指针离开热区而收回。
  void _scheduleHideWindowControls({
    Duration delay = const Duration(milliseconds: 280),
  }) {
    _windowControlsHideTimer?.cancel();
    _windowControlsHideTimer = Timer(delay, () {
      if (!mounted || !_windowControlsShown) return;
      setState(() => _windowControlsShown = false);
    });
  }

  /// 热区内下滑：累计到阈值即唤出（并保留 [_windowControlsGestureHold]）。
  void _onWindowControlsDragUpdate(DragUpdateDetails details) {
    _windowControlsDragAccum += details.delta.dy;
    if (_windowControlsDragAccum < _windowControlsDragReveal) return;
    _windowControlsDragAccum = 0;
    _showWindowControls(hold: _windowControlsGestureHold);
  }

  void _onWindowControlsDragEnd() => _windowControlsDragAccum = 0;

  /// 取消延迟隐藏计时器（由 [_NavHeaderState.dispose] 调用）。
  void _disposeWindowControls() {
    _windowControlsHideTimer?.cancel();
  }
}

/// 无边框方案下的窗口按钮组（分隔线 + 最小化/最大化/关闭）。
class _NavHeaderWindowControlsSlot extends StatelessWidget {
  const _NavHeaderWindowControlsSlot({
    required this.controlsHidden,
    required this.autoHideControls,
    required this.onShow,
    required this.onHide,
  });

  final bool controlsHidden;
  final bool autoHideControls;
  final VoidCallback onShow;
  final VoidCallback onHide;

  @override
  Widget build(BuildContext context) {
    return AnimatedOpacity(
      opacity: controlsHidden ? 0 : 1,
      duration: animDuration(context, const Duration(milliseconds: 180)),
      curve: Curves.easeOut,
      child: ExcludeFocus(
        excluding: controlsHidden,
        child: IgnorePointer(
          ignoring: controlsHidden,
          // 指针停在按钮上时保持显示（在热区外也能续命）。
          child: MouseRegion(
            onEnter: autoHideControls ? (_) => onShow() : null,
            onExit: autoHideControls ? (_) => onHide() : null,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(width: 6),
                Container(
                  width: 1,
                  height: 20,
                  color: Theme.of(context).colorScheme.outlineVariant
                      .withValues(alpha: 0.5),
                ),
                const SizedBox(width: 6),
                const WindowControls(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 右上角热区：悬停或向下拖动都可唤出窗口按钮（含手势唤醒条）。
class _NavHeaderWindowControlsTrigger extends StatelessWidget {
  const _NavHeaderWindowControlsTrigger({
    required this.controlsHidden,
    required this.onShow,
    required this.onHide,
    required this.onDragUpdate,
    required this.onDragEnd,
  });

  final bool controlsHidden;
  final VoidCallback onShow;
  final VoidCallback onHide;
  final ValueChanged<DragUpdateDetails> onDragUpdate;
  final VoidCallback onDragEnd;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => onShow(),
      onExit: (_) => onHide(),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragUpdate: onDragUpdate,
        onVerticalDragEnd: (_) => onDragEnd(),
        onVerticalDragCancel: onDragEnd,
        child: Stack(
          children: [
            // 类似手机 Home 指示条：按钮隐藏时显示，提示可从这里
            // 悬停 / 下滑唤出窗口按钮。
            Positioned(
              top: _windowControlsLineTop,
              left: 0,
              right: 0,
              child: IgnorePointer(
                child: Center(
                  child: AnimatedOpacity(
                    opacity: controlsHidden ? 0.45 : 0,
                    duration: animDuration(
                      context,
                      const Duration(milliseconds: 180),
                    ),
                    child: Container(
                      width: _windowControlsLineWidth,
                      height: _windowControlsLineHeight,
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                        borderRadius: BorderRadius.circular(
                          _windowControlsLineHeight / 2,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
