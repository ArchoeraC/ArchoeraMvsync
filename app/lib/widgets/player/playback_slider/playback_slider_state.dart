// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../playback_slider.dart';

class _PlaybackSliderState extends State<PlaybackSlider>
    with TickerProviderStateMixin {
  /// 细条状态圆点直径（与主题 thumb（半径 6）一致，悬停切换不跳动）。
  static const double _barThumbSize = 12;

  /// 拖动态轨道加粗到的系数（相对静止轨道粗细）。
  static const double _dragTrackScale = 2.0;

  bool _hovered = false;
  bool _dragging = false;
  bool _barDragging = false;
  bool _pressing = false;
  double _barValue = 0;

  /// 交互态进度（0 = 静止简洁细条，1 = 悬停/拖动展开）。
  /// 轨道粗细、圆点直径与滑块圆点都由它平滑驱动，避免细条 ↔ 拖动
  /// 之间「瞬间跳变」的硬切观感。
  late final AnimationController _activeCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
    reverseDuration: const Duration(milliseconds: 240),
  );

  /// 当前是否应处于展开态：
  /// - 任意拖动（含 `showThumb=false` 的纯条，拖动时轨道同样平滑加粗）；
  /// - 或允许显示滑块（[PlaybackSlider.showThumb]）且指针悬停。
  bool get _active =>
      _dragging || _barDragging || (widget.showThumb && _hovered);

  /// 依当前 [_active] 启停展开动画（性能模式下直切）。
  void _syncActive() {
    final target = _active ? 1.0 : 0.0;
    if (noAnim(context)) {
      _activeCtrl.value = target;
      return;
    }
    if (target == 1) {
      _activeCtrl.forward();
    } else {
      _activeCtrl.reverse();
    }
  }

  /// 过渡发光呼吸（对齐 SPlayer `s-slider-breathe`：1.4s 往返）；仅
  /// [PlaybackSlider.glow] 为真时运转，性能模式（noAnim）下停在中间值。
  /// 时长在 [_syncGlow] 里按性能模式赋值（late 初始化时不得读 MediaQuery）。
  late final AnimationController _glowCtrl = AnimationController(vsync: this);

  @override
  void initState() {
    super.initState();
    _glowCtrl.value = widget.glow ? 0.5 : 0;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncGlow();
    // 性能模式切换后按当前交互态直切（不影响已在进行中的悬停/拖动）。
    _syncActive();
  }

  @override
  void didUpdateWidget(covariant PlaybackSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.glow != widget.glow) _syncGlow();
    if (oldWidget.showThumb != widget.showThumb) _syncActive();
  }

  /// 依当前 [PlaybackSlider.glow] 启停呼吸动画。
  void _syncGlow() {
    _glowCtrl.duration = animDuration(
      context,
      const Duration(milliseconds: 1400),
    );
    if (widget.glow) {
      if (noAnim(context)) {
        _glowCtrl.stop();
        _glowCtrl.value = 0.5;
      } else {
        _glowCtrl.repeat(reverse: true);
      }
    } else {
      _glowCtrl.stop();
      _glowCtrl.value = 0;
    }
  }

  @override
  void dispose() {
    _glowCtrl.dispose();
    _activeCtrl.dispose();
    super.dispose();
  }

  /// 悬停指针相对本组件左缘的 x（用于时间提示定位）。
  double? _hoverDx;

  /// 时间提示渲染在**最近 Overlay** 中：可溢出进度条/播放条容器，从而与
  /// 轨道拉开间距，且不改变容器尺寸（气泡定位见 [_buildOverlayTip]）。
  final OverlayPortalController _tipController = OverlayPortalController(
    debugLabel: 'playback-progress-tip',
  );

  /// 最近一次布局算得的轨道矩形（Overlay 气泡据此换算时间并定位）。
  Rect _trackRect = Rect.zero;

  /// 时间提示当前是否应显示（悬停 / 拖动中，且进度可换算）。
  bool get _tipVisible =>
      widget.showTooltip &&
      widget.max > 1 &&
      (_hovered || _dragging || _barDragging);

  /// 依当前状态显示/隐藏 Overlay 时间提示。仅在事件回调中调用（不得在
  /// build/布局期间调用 [OverlayPortalController.show]/[hide]）。
  void _syncTip() {
    if (_tipVisible) {
      _tipController.show();
    } else if (_tipController.isShowing) {
      _tipController.hide();
    }
  }

  /// 奇怪的特效是否激活（进度条反向：从右向左填充、拖点映射同步反向）。
  bool get _prank => widget.allowPrank && aprilFoolsActiveNotifier.value;

  @override
  Widget build(BuildContext context) {
    // 奇怪的特效激活时重建整条进度条（含时间提示映射）。
    return ValueListenableBuilder<bool>(
      valueListenable: aprilFoolsActiveNotifier,
      builder: (BuildContext context, bool _, Widget? _) => _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return OverlayPortal.overlayChildLayoutBuilder(
      controller: _tipController,
      overlayChildBuilder: _buildOverlayTip,
      child: MouseRegion(
        onEnter: (_) {
          setState(() => _hovered = true);
          _syncActive();
          _syncTip();
        },
        onExit: (_) {
          setState(() => _hovered = false);
          _syncActive();
          _syncTip();
        },
        onHover: (e) => setState(() => _hoverDx = e.localPosition.dx),
        cursor: SystemMouseCursors.click,
        child: SizedBox(
          height: widget.height,
          child: LayoutBuilder(
            builder: (context, c) {
              // 缓存轨道矩形供 Overlay 气泡复用（不在 build 中触发重建）。
              final rect = _trackRect = _trackRectFor(
                context,
                c.maxWidth,
                c.maxHeight,
              );
              return AnimatedBuilder(
                animation: _activeCtrl,
                builder: (context, _) {
                  final t = Curves.easeOutCubic.transform(_activeCtrl.value);
                  // 悬停/拖动展开 Material Slider；其余保持简洁细条。
                  // （showThumb=false 纯条永不展开 Slider，只走细条路径。）
                  final expanded =
                      widget.showThumb &&
                      (_hovered || _dragging) &&
                      !_barDragging;
                  if (!expanded) {
                    return _buildBar(scheme, rect, t);
                  }
                  return _buildSlider(scheme, rect, t);
                },
              );
            },
          ),
        ),
      ),
    );
  }

  Rect _trackRectFor(BuildContext context, double width, double height) {
    final st = SliderTheme.of(context);
    final overlayW =
        st.overlayShape?.getPreferredSize(true, false).width ??
        (st.thumbShape?.getPreferredSize(true, false).width ?? 24.0);
    final trackH = widget.trackHeight ?? st.trackHeight ?? 4.0;
    final trackW = (width - overlayW).clamp(0.0, double.infinity);
    return Rect.fromLTWH(
      (overlayW - trackH) / 2,
      (height - trackH) / 2,
      trackW,
      trackH,
    );
  }

  /// Overlay 时间提示：按指针在轨道上的横向位置换算时间；若
  /// [PlaybackSlider.tooltipLyric] 提供且有对应歌词，则在时间旁一并显示
  /// 该时刻的歌词行——悬停即「定位歌词」，便于拖动前确认落点。
  ///
  /// 用 [OverlayChildLayoutInfo.childPaintTransform] 把气泡放进 Overlay，
  /// 使其可位于进度条上方容器之外（不撑高/撑宽任何容器）。
  Widget _buildOverlayTip(BuildContext context, OverlayChildLayoutInfo info) {
    final rect = _trackRect;
    if (!_tipVisible ||
        rect.width <= 0 ||
        info.childPaintTransform.determinant() == 0) {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;
    final ratio = widget.max <= 0
        ? 0.0
        : (widget.value / widget.max).clamp(0.0, 1.0);
    // 拖动中按滑块值定位（拖动时不再有 hover 事件，_hoverDx 会滞后）；
    // 悬停按指针位置；细条触摸拖动按拖动位置。
    final double dx;
    if (_barDragging) {
      dx = _hoverDx ?? (rect.left + rect.width * ratio);
    } else if (_dragging) {
      dx = rect.left + rect.width * ratio;
    } else {
      dx = _hoverDx ?? rect.center.dx;
    }
    final t = ((dx - rect.left) / rect.width).clamp(0.0, 1.0);
    // 奇怪的特效：指针 x 对应的实际进度 = 反向映射（与拖动/填充一致）。
    final valueT = _prank ? 1.0 - t : t;
    final ms = (valueT * widget.max).round();
    final text = formatClock(Duration(milliseconds: ms));
    final lyric = widget.tooltipLyric?.call(ms.toDouble());
    return Transform(
      transform: info.childPaintTransform,
      // 与进度条同尺寸的坐标盒：气泡在盒内按指针居中、贴边夹取，垂直方向
      // 允许落在盒顶之上（Overlay 不裁剪）。
      child: SizedBox(
        width: info.childSize.width,
        height: info.childSize.height,
        child: IgnorePointer(
          child: CustomSingleChildLayout(
            delegate: ProgressHoverTipLayout(dx: dx, trackTop: rect.top),
            child: progressHoverTipBubble(scheme, text, lyric),
          ),
        ),
      ),
    );
  }

  Widget _buildSlider(ColorScheme scheme, Rect rect, double t) {
    // 展开态：轨道随 t 平滑加粗、圆点随 t 平滑放大；静止时回落到基础值。
    final st = SliderTheme.of(context);
    final baseTrack = widget.trackHeight ?? st.trackHeight;
    final baseThumb = st.thumbShape is RoundSliderThumbShape
        ? (st.thumbShape! as RoundSliderThumbShape).enabledThumbRadius
        : 6.0;
    // 圆点：静止细条无圆点，展开时从 0 长到基础半径，收起时缩回。
    final thumbRadius = baseThumb * t;
    return Stack(
      alignment: Alignment.center,
      clipBehavior: Clip.none,
      children: [
        _maybeMirror(
          SliderTheme(
            data: st.copyWith(
              trackHeight: baseTrack == null
                  ? null
                  : baseTrack * (1.0 + (_dragTrackScale - 1.0) * t),
              activeTrackColor: widget.buffering
                  ? scheme.primary.withValues(alpha: 0.35)
                  : null,
              thumbShape: RoundSliderThumbShape(
                enabledThumbRadius: thumbRadius,
              ),
            ),
            child: Slider(
              value: widget.value,
              max: widget.max,
              onChangeStart: (v) {
                setState(() => _dragging = true);
                _syncActive();
                _syncTip();
              },
              onChangeEnd: (v) {
                setState(() => _dragging = false);
                _syncActive();
                _syncTip();
                widget.onChangeEnd?.call(v);
              },
              onChanged: widget.onChanged,
            ),
          ),
        ),
        if (widget.buffering) _bufferLayer(scheme, rect),
      ],
    );
  }

  /// 奇怪的特效下水平镜像控件：填充从右缘开始、拖动方向同步反向，
  /// 命中测试跟随镜像（[Transform.transformHitTests] = true）保证手感一致。
  Widget _maybeMirror(Widget child) {
    if (!_prank) return child;
    return Transform(
      alignment: Alignment.center,
      transform: Matrix4.identity()..setEntry(0, 0, -1.0),
      transformHitTests: true,
      child: child,
    );
  }

  Widget _buildBar(ColorScheme scheme, Rect rect, double t) {
    final max = widget.max <= 0 ? 1.0 : widget.max;
    final ratio = (widget.value / max).clamp(0.0, 1.0);
    final trackColor = scheme.onSurface.withValues(alpha: 0.12);
    final progressColor = widget.buffering
        ? scheme.primary.withValues(alpha: 0.4)
        : scheme.primary;

    double valueAt(double dx) {
      final t = ((dx - rect.left) / rect.width).clamp(0.0, 1.0);
      return (_prank ? 1.0 - t : t) * max;
    }

    // 拖动/展开态：轨道相对静止高度平滑加粗（居中放大，不改变轨道位
    // 置与进度映射），避免细条 → 拖动粗条之间硬切跳变。
    final barTrack = rect.height * (1.0 + (_dragTrackScale - 1.0) * t);
    final barRect = Rect.fromLTWH(
      rect.left,
      rect.center.dy - barTrack / 2,
      rect.width,
      barTrack,
    );

    // 进度填充矩形：跟随当前（可能加粗后的）轨道矩形；奇怪的特效下从
    // 右缘向左生长。
    Rect progressRect() {
      final filled = rect.width * ratio;
      final left = _prank ? rect.left + rect.width - filled : rect.left;
      return Rect.fromLTWH(left, barRect.top, filled, barRect.height);
    }

    // 当前进度的横向位置（拖动圆点用）。
    double valueDx() => _prank
        ? rect.left + rect.width * (1 - ratio)
        : rect.left + rect.width * ratio;

    void endBarDrag(double v) {
      if (!_barDragging) return;
      setState(() => _barDragging = false);
      _syncActive();
      _syncTip();
      widget.onChangeEnd?.call(v);
    }

    // 拖动圆点：直径与展开态 Slider 圆点（基础半径 × t，直径 12×t）
    // 严格一致，随 t 从 0 渐显并放大，收起时同步缩回 —— 避免悬停离开
    // 切回细条时圆点反而比展开态更大。
    final thumbSize = _barThumbSize * t;

    final stack = Stack(
      alignment: Alignment.center,
      clipBehavior: Clip.none,
      children: [
        Positioned.fromRect(
          rect: barRect,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: ColoredBox(color: trackColor),
          ),
        ),
        // 切歌过渡发光：已播放段外围双层柔光 + 呼吸（对齐 SPlayer
        // `.s-slider--glow`，发光画在填充同矩形、靠 Stack 不裁剪溢出）。
        if (widget.glow && !widget.buffering && ratio > 0)
          Positioned.fromRect(
            rect: progressRect(),
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: _glowCtrl,
                builder: (context, _) {
                  // 呼吸系数 1.0 → 1.25（对齐 0.8→0.95 / 0.35→0.5 的比例）。
                  final k =
                      1.0 + 0.25 * Curves.easeInOut.transform(_glowCtrl.value);
                  return DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(3),
                      boxShadow: [
                        BoxShadow(
                          color: scheme.primary.withValues(alpha: 0.8 * k),
                          blurRadius: 3,
                        ),
                        BoxShadow(
                          color: scheme.primary.withValues(alpha: 0.35 * k),
                          blurRadius: 8,
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        Positioned.fromRect(
          rect: progressRect(),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: ColoredBox(color: progressColor),
          ),
        ),
        if (widget.buffering) _bufferLayer(scheme, barRect),
        // 触摸拖动：细条无滑块，补一个跟随的圆点（时间提示走 Overlay）。
        // showThumb=false（Vutron 纯条）时连这个圆点也不画。
        if (widget.showThumb && (_barDragging || t > 0.001))
          Positioned(
            left: (valueDx() - thumbSize / 2).clamp(
              rect.left,
              rect.right - thumbSize,
            ),
            top: rect.center.dy - thumbSize / 2,
            child: IgnorePointer(
              child: Opacity(
                opacity: (t * 2).clamp(0.0, 1.0),
                child: Container(
                  width: thumbSize,
                  height: thumbSize,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
    if (widget.onChanged == null && widget.onChangeEnd == null) return stack;
    // 细条交互：点按/拖动都有可见反馈（按下色层 + 拖动加粗）。
    final bandTop = (rect.center.dy - 14).clamp(0.0, double.infinity);
    final bandBottom = (widget.height - rect.center.dy - 14).clamp(
      0.0,
      double.infinity,
    );
    return SStateOverlay(
      pressed: _pressing || _barDragging,
      hovered: _hovered,
      borderRadius: BorderRadius.circular(8),
      overlayPadding: EdgeInsets.only(top: bandTop, bottom: bandBottom),
      stateColor: scheme.primary,
      pressedColor: scheme.primary.withValues(alpha: 0.08),
      hoverColor: scheme.primary.withValues(alpha: 0.04),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) {
          if (!_pressing) setState(() => _pressing = true);
        },
        onTapUp: (d) {
          if (_pressing) setState(() => _pressing = false);
          final v = valueAt(d.localPosition.dx);
          widget.onChanged?.call(v);
          widget.onChangeEnd?.call(v);
        },
        onTapCancel: () {
          if (_pressing) setState(() => _pressing = false);
        },
        onHorizontalDragStart: (d) {
          _hoverDx = d.localPosition.dx;
          _barValue = valueAt(d.localPosition.dx);
          setState(() => _barDragging = true);
          _syncActive();
          _syncTip();
          widget.onChanged?.call(_barValue);
        },
        onHorizontalDragUpdate: (d) {
          _hoverDx = d.localPosition.dx;
          _barValue = valueAt(d.localPosition.dx);
          // 拖动位置变化需让 Overlay 气泡跟随：更新即触发重建。
          setState(() {});
          widget.onChanged?.call(_barValue);
        },
        onHorizontalDragEnd: (d) => endBarDrag(valueAt(d.localPosition.dx)),
        onHorizontalDragCancel: () => endBarDrag(_barValue),
        child: stack,
      ),
    );
  }

  Widget _bufferLayer(ColorScheme scheme, Rect rect) {
    return Positioned.fromRect(
      rect: rect,
      child: IgnorePointer(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: LinearProgressIndicator(
            minHeight: rect.height,
            color: scheme.primary,
            backgroundColor: Colors.transparent,
          ),
        ),
      ),
    );
  }
}
