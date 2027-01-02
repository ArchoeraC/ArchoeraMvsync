// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 播放条「整条填充」进度样式的 seek 交互层。
///
/// 该样式去掉了顶部 22px 细进度条，改为整条播放条背景填充进度；因此 seek
/// 交互也铺到整条：
/// - 空白处点按 / 水平拖动 = seek（点按落点即目标位置）；
/// - 覆盖在控件上的手势仍归控件：按钮的点击、音量条的水平拖动优先（叶节点
///   手势竞技场先入先胜），不会被本层抢走；
/// - 悬停显示时间气泡（含可选歌词），与全屏播放器共用
///   `progressHoverTipBubble` / `ProgressHoverTipLayout`。
///
/// 本层作为播放条内容的**父级**（而不是 Stack 上层），因此不会挡住封面、
/// 标题、按钮等子控件的命中测试；`HitTestBehavior.translucent` 保证落在文字
/// 等不透明绘制区上时本层仍参与手势竞技场。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/lyrics/lyric_line.dart';
import '../../services/playback/playback_notifier.dart';
import '../../stores/app_prefs.dart';
import '../../stores/lyrics_provider.dart';
import '../../utils/format.dart';
import '../common/press_feedback.dart';
import 'progress_hover_tip.dart';

class BarSeekArea extends ConsumerStatefulWidget {
  const BarSeekArea({
    super.key,
    required this.child,
    this.enabled = true,
    this.onDragChanged,
    this.onSeekEnd,
  });

  final Widget child;

  /// 是否有可播放源（无源时禁用拖动 / 点按 seek）。
  final bool enabled;

  /// 拖动中的进度（ms）；调用方据此让整条填充跟随手指。
  final ValueChanged<double>? onDragChanged;

  /// 松手后的回调（调用方清理拖动态；seek 由本组件发起）。
  final ValueChanged<double>? onSeekEnd;

  @override
  ConsumerState<BarSeekArea> createState() => _BarSeekAreaState();
}

class _BarSeekAreaState extends ConsumerState<BarSeekArea> {
  final OverlayPortalController _tipController = OverlayPortalController(
    debugLabel: 'bar-progress-tip',
  );

  bool _hovered = false;
  bool _dragging = false;
  bool _pressing = false;

  /// 指针/拖动点相对播放条左缘的 x（用于气泡定位）。
  ///
  /// 用 [ValueNotifier] 驱动：鼠标每移动一像素都 setState 会重建整条播放条
  /// （本层是内容的父级），这里只让 Overlay 里的气泡重建。
  final ValueNotifier<double?> _hoverDx = ValueNotifier<double?>(null);

  /// 播放条宽度（布局回调写入；仅用于手势坐标换算）。
  double _width = 0;

  /// 当前时长（ms）与歌词组（build 写入；手势/气泡回调读取）。
  int _durationMs = 0;
  List<LyricGroup> _groups = const [];

  /// 悬停提示开关（build 写入；事件回调读取，避免在回调里 read 偏好）。
  bool _showTooltip = true;

  /// 拖动中的最后位置（拖动取消时回退用）。
  double _lastMs = 0;

  @override
  void dispose() {
    _hoverDx.dispose();
    super.dispose();
  }

  bool get _tipVisible =>
      widget.enabled &&
      _showTooltip &&
      _durationMs > 1 &&
      (_hovered || _dragging);

  /// 依当前状态显示/隐藏 Overlay 时间气泡。仅在事件回调中调用（不得在
  /// build/布局期间调用 [OverlayPortalController.show]/[hide]）。
  void _syncTip() {
    if (_tipVisible) {
      _tipController.show();
    } else if (_tipController.isShowing) {
      _tipController.hide();
    }
  }

  /// 播放条左缘 x → 毫秒。
  double _msAt(double dx) {
    if (_durationMs < 1 || _width <= 0) return 0;
    final t = (dx / _width).clamp(0.0, 1.0);
    return t * _durationMs;
  }

  void _dragTo(double dx) {
    _lastMs = _msAt(dx);
    widget.onDragChanged?.call(_lastMs);
  }

  void _endDrag(double ms) {
    if (!_dragging) return;
    setState(() => _dragging = false);
    _syncTip();
    widget.onSeekEnd?.call(ms);
    unawaited(_seek(ms));
  }

  void _tapAt(double dx) {
    final ms = _msAt(dx);
    widget.onSeekEnd?.call(ms);
    unawaited(_seek(ms));
  }

  Future<void> _seek(double ms) async {
    final prefs = ref.read(appPrefsProvider);
    // 吸附是进度条的共用设置：松手吸附到最近歌词行。
    final target = prefs.snapToLyric ? (nearestLyricMs(_groups, ms) ?? ms) : ms;
    try {
      await ref
          .read(playbackProvider.notifier)
          .seek(Duration(milliseconds: target.round()));
    } catch (_) {
      // 错误已记入播放日志
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(appPrefsProvider);
    // 只需时长（气泡按落点换算时间）；不订阅位置，避免本层每 50ms 重建
    // （位置的高频刷新由 BarProgressFill 自己订阅）。
    final dur = ref.watch(playbackProvider.select((s) => s.duration));
    _durationMs = dur.inMilliseconds;
    _showTooltip = prefs.showProgressTooltip;
    // 吸附与悬停歌词都需要歌词；两者都关闭时不订阅（避免无谓重建）。
    _groups = (prefs.showProgressTooltip || prefs.snapToLyric)
        ? ref
              .watch(currentLyricsProvider)
              .maybeWhen(data: (l) => l, orElse: () => const <LyricGroup>[])
        : const <LyricGroup>[];

    return OverlayPortal.overlayChildLayoutBuilder(
      controller: _tipController,
      overlayChildBuilder: _buildOverlayTip,
      child: MouseRegion(
        cursor: widget.enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onEnter: (e) {
          _hoverDx.value = e.localPosition.dx;
          setState(() => _hovered = true);
          _syncTip();
        },
        onExit: (_) {
          setState(() => _hovered = false);
          _syncTip();
        },
        onHover: (e) => _hoverDx.value = e.localPosition.dx,
        child: SStateOverlay(
          pressed: _pressing || _dragging,
          hovered: _hovered,
          stateColor: Theme.of(context).colorScheme.primary,
          pressedColor: Theme.of(context).colorScheme.primary.withValues(
            alpha: 0.06,
          ),
          hoverColor: Colors.transparent,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTapDown: widget.enabled
                ? (_) {
                    if (!_pressing) setState(() => _pressing = true);
                  }
                : null,
            onTapUp: widget.enabled
                ? (d) {
                    if (_pressing) setState(() => _pressing = false);
                    _tapAt(d.localPosition.dx);
                  }
                : null,
            onTapCancel: widget.enabled
                ? () {
                    if (_pressing) setState(() => _pressing = false);
                  }
                : null,
            onHorizontalDragStart: widget.enabled
                ? (d) {
                    _hoverDx.value = d.localPosition.dx;
                    setState(() => _dragging = true);
                    _syncTip();
                    _dragTo(d.localPosition.dx);
                  }
                : null,
            onHorizontalDragUpdate: widget.enabled
                ? (d) {
                    _hoverDx.value = d.localPosition.dx;
                    _dragTo(d.localPosition.dx);
                  }
                : null,
            onHorizontalDragEnd: widget.enabled
                ? (d) => _endDrag(_msAt(d.localPosition.dx))
                : null,
            onHorizontalDragCancel: widget.enabled
                ? () => _endDrag(_lastMs)
                : null,
            child: LayoutBuilder(
              builder: (context, constraints) {
                _width = constraints.maxWidth;
                return widget.child;
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildOverlayTip(BuildContext context, OverlayChildLayoutInfo info) {
    if (!_tipVisible ||
        info.childSize.width <= 0 ||
        info.childPaintTransform.determinant() == 0) {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;
    return Transform(
      transform: info.childPaintTransform,
      // 与播放条同尺寸的坐标盒：气泡在盒内按指针居中、贴边夹取，垂直方向
      // 允许落在盒顶之上（Overlay 不裁剪）。
      child: SizedBox(
        width: info.childSize.width,
        height: info.childSize.height,
        child: IgnorePointer(
          child: ValueListenableBuilder<double?>(
            valueListenable: _hoverDx,
            builder: (context, hoverDx, _) {
              final dx = hoverDx ?? info.childSize.width * 0.5;
              final t = (dx / info.childSize.width).clamp(0.0, 1.0);
              final ms = (t * _durationMs).round();
              return CustomSingleChildLayout(
                // trackTop = 0：气泡底边落在播放条顶边上方。
                delegate: ProgressHoverTipLayout(dx: dx, trackTop: 0),
                child: progressHoverTipBubble(
                  scheme,
                  formatClock(Duration(milliseconds: ms)),
                  lyricTextAt(_groups, ms),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
