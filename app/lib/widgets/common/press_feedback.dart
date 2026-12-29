// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 统一的按压/悬停/聚焦状态层（参考 SPlayer-Next dux-shell 的 StateLayer）：
/// - Hover / Pressed / Focus 只改变表面覆盖色，不做按钮缩放或位移；
/// - 覆盖层画在内容之上并裁剪到圆角，避免被自定义不透明背景遮挡
///   （Material InkWell 的 ink 会被子级 Container 背景盖住）；
/// - 性能模式（`MediaQuery.disableAnimations`）下时长归零，但保留静态的
///   按下色块，不再出现「性能模式下点了完全没反馈」；
/// - 键盘可达（Enter/Space 激活），聚焦显示 2px 主色环（对齐 UI 基准）。
///
/// 颜色 token 对齐 `ArchoeraMusic-UI`（commit 60e53c40）：
/// hover `onSurface @ 5%`、pressed `onSurface @ 8%`、focus `onSurface @ 10%`。
library;

import 'package:flutter/gestures.dart'
    show
        kPrimaryButton,
        PointerCancelEvent,
        PointerDeviceKind,
        PointerDownEvent,
        PointerUpEvent;
import 'package:material_ui/material_ui.dart';

import 'anim.dart';

/// 状态层色块不透明度（对齐 UI 设计基准 tokens）。
const double kStateHoverAlpha = 0.05;
const double kStatePressedAlpha = 0.08;
const double kStateFocusAlpha = 0.10;

/// 状态过渡时长（对齐 UI 设计基准 motion.fast）。
const Duration kStateLayerDuration = Duration(milliseconds: 150);

/// 供测试/外部状态读取的覆盖层 Key。
const ValueKey<String> kStateLayerOverlayKey = ValueKey<String>(
  '__s_state_layer_overlay__',
);

/// 统一的按压反馈包装（替代裸 GestureDetector / 被背景遮挡的 InkWell）。
///
/// [onTap] 为 null 且没有其它手势回调时视为不可交互：不显示 hover/pressed，
/// 鼠标指针保持普通箭头。
class SStateLayer extends StatefulWidget {
  const SStateLayer({
    super.key,
    required this.child,
    this.onTap,
    this.onTapDown,
    this.onTapUp,
    this.onTapCancel,
    this.onLongPress,
    this.onSecondaryTap,
    this.enabled = true,
    this.selected,
    this.borderRadius,
    this.stateColor,
    this.hoverColor,
    this.pressedColor,
    this.focusColor,
    this.focusRingColor,
    this.duration = kStateLayerDuration,
    this.mouseCursor,
    this.pressedScale = 1.0,
    this.semanticLabel,
    this.semanticsButton = true,
    this.excludeFromSemantics = false,
    this.behavior = HitTestBehavior.opaque,
    this.focusNode,
    this.autofocus = false,
    this.showFocusRing = true,
    this.enableHover = true,
    this.onHoverChanged,
    this.onFocusChange,
  });

  final Widget child;

  final VoidCallback? onTap;
  final GestureTapDownCallback? onTapDown;
  final GestureTapUpCallback? onTapUp;
  final GestureTapCallback? onTapCancel;
  final GestureLongPressCallback? onLongPress;
  final GestureTapCallback? onSecondaryTap;

  /// false 时不响应点击、不显示任何状态反馈。
  final bool enabled;

  /// 语义选中态（导航项 / 分段项等）。
  final bool? selected;

  /// 覆盖层圆角；null = 直角。
  final BorderRadius? borderRadius;

  /// 状态层基准色（默认 `colorScheme.onSurface`）。
  final Color? stateColor;

  /// 显式覆盖各状态色（如主色按钮上用 `onPrimary` 叠加）。
  final Color? hoverColor;
  final Color? pressedColor;
  final Color? focusColor;

  /// 键盘聚焦环颜色（默认 `colorScheme.primary`）。
  final Color? focusRingColor;

  final Duration duration;
  final MouseCursor? mouseCursor;

  /// 按下缩放（默认 1.0；UI 基准要求按钮不缩放，仅特殊非按钮表面可按需启用）。
  final double pressedScale;

  final String? semanticLabel;
  final bool semanticsButton;
  final bool excludeFromSemantics;
  final HitTestBehavior behavior;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool showFocusRing;
  final bool enableHover;

  /// 指针进入/离开回调（供调用方在悬停时切换额外遮罩/图标）。
  final ValueChanged<bool>? onHoverChanged;

  /// 键盘焦点变化回调（供调用方在聚焦时滚动到可视区等）。
  final ValueChanged<bool>? onFocusChange;

  @override
  State<SStateLayer> createState() => _SStateLayerState();
}

class _SStateLayerState extends State<SStateLayer> {
  bool _hovered = false;
  bool _pressed = false;
  bool _focused = false;
  bool _pointerDown = false;
  _SStateLayerState? _parent;
  bool _childPressed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final parent = _SStateLayerParent.maybeOf(context);
    if (_parent != parent) {
      if (_pressed) _parent?.markChildPressed(this, false);
      _parent = parent;
      if (_pressed) _parent?.markChildPressed(this, true);
    }
  }

  @override
  void dispose() {
    if (_pressed) _parent?.markChildPressed(this, false);
    super.dispose();
  }

  void markChildPressed(_SStateLayerState child, bool value) {
    _childPressed = value;
    if (value && _pressed) {
      _pressed = false;
      if (mounted) setState(() {});
    }
  }

  bool get _interactive =>
      widget.enabled &&
      (widget.onTap != null ||
          widget.onTapDown != null ||
          widget.onTapUp != null ||
          widget.onLongPress != null ||
          widget.onSecondaryTap != null);

  @override
  void didUpdateWidget(covariant SStateLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_interactive && (_hovered || _pressed || _focused)) {
      _hovered = false;
      _pressed = false;
      _focused = false;
    }
  }

  void _setHover(bool value) {
    if (!widget.enableHover) return;
    final next = value && _interactive;
    if (_hovered != next) setState(() => _hovered = next);
    widget.onHoverChanged?.call(next);
  }

  void _setPressed(bool value) {
    final next = value && _interactive;
    if (_pressed == next) return;
    _pressed = next;
    _parent?.markChildPressed(this, next);
    setState(() {});
  }

  void _onPointerDown(PointerDownEvent e) {
    if (!_interactive) return;
    if (e.kind == PointerDeviceKind.mouse &&
        (e.buttons & kPrimaryButton) == 0) {
      return;
    }
    _pointerDown = true;
    // 命中路径按「父 → 子」派发，此处子状态层尚未收到 pointerDown；
    // 等本轮事件派发结束（微任务）再确认是否有子状态层接管了这次按压，
    // 有则父级不叠加按下层（避免点行内按钮把整行也压暗）。
    Future<void>.microtask(() {
      if (!mounted || !_pointerDown || _childPressed) return;
      _setPressed(true);
    });
  }

  void _onPointerUp(PointerUpEvent e) {
    _pointerDown = false;
    _setPressed(false);
  }

  void _onPointerCancel(PointerCancelEvent e) {
    _pointerDown = false;
    _setPressed(false);
  }

  void _activate() {
    if (!_interactive) return;
    widget.onTap?.call();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final stateColor = widget.stateColor ?? scheme.onSurface;
    final hoverColor =
        widget.hoverColor ?? stateColor.withValues(alpha: kStateHoverAlpha);
    final pressedColor =
        widget.pressedColor ?? stateColor.withValues(alpha: kStatePressedAlpha);
    final focusColor =
        widget.focusColor ?? stateColor.withValues(alpha: kStateFocusAlpha);

    final cursor =
        widget.mouseCursor ??
        (_interactive ? SystemMouseCursors.click : SystemMouseCursors.basic);

    Widget content = widget.child;
    if (widget.pressedScale != 1.0) {
      content = AnimatedScale(
        scale: _pressed ? widget.pressedScale : 1.0,
        duration: animDuration(context, widget.duration),
        curve: Curves.easeOut,
        child: content,
      );
    }

    final overlay = SStateOverlay(
      pressed: _pressed,
      hovered: _hovered,
      focused: _focused,
      borderRadius: widget.borderRadius,
      hoverColor: hoverColor,
      pressedColor: pressedColor,
      focusColor: focusColor,
      duration: widget.duration,
      child: content,
    );

    Widget result = FocusableActionDetector(
      enabled: _interactive,
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      mouseCursor: cursor,
      onFocusChange: (focused) {
        if (_focused != focused) setState(() => _focused = focused);
        widget.onFocusChange?.call(focused);
      },
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            _activate();
            return null;
          },
        ),
        ButtonActivateIntent: CallbackAction<ButtonActivateIntent>(
          onInvoke: (_) {
            _activate();
            return null;
          },
        ),
      },
      // Listener 在 FocusableActionDetector 内层、手势识别器外层：
      // 命中路径为「子先父后」，子状态层按下时已先通知父级，父级据此跳过。
      child: _SStateLayerParent(
        state: this,
        child: Listener(
          behavior: widget.behavior,
          onPointerDown: _onPointerDown,
          onPointerUp: _onPointerUp,
          onPointerCancel: _onPointerCancel,
          child: MouseRegion(
            cursor: cursor,
            onEnter: (_) => _setHover(true),
            onExit: (_) => _setHover(false),
            child: GestureDetector(
              behavior: widget.behavior,
              onTap: _interactive && widget.onTap != null ? _activate : null,
              onTapDown: _interactive
                  ? (d) {
                      if (!_childPressed) _setPressed(true);
                      widget.onTapDown?.call(d);
                    }
                  : null,
              onTapUp: _interactive
                  ? (d) {
                      _setPressed(false);
                      widget.onTapUp?.call(d);
                    }
                  : null,
              onTapCancel: _interactive
                  ? () {
                      _setPressed(false);
                      widget.onTapCancel?.call();
                    }
                  : null,
              onLongPress: _interactive ? widget.onLongPress : null,
              onSecondaryTap: _interactive ? widget.onSecondaryTap : null,
              child: overlay,
            ),
          ),
        ),
      ),
    );

    if (widget.showFocusRing && _focused && _interactive) {
      result = Stack(
        clipBehavior: Clip.none,
        children: [
          result,
          Positioned.fill(
            top: -2,
            left: -2,
            right: -2,
            bottom: -2,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: _expandedRadius(widget.borderRadius, 2),
                  border: Border.all(
                    color: widget.focusRingColor ?? scheme.primary,
                    width: 2,
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }

    if (widget.excludeFromSemantics) return result;
    return Semantics(
      button: widget.semanticsButton,
      enabled: _interactive,
      selected: widget.selected,
      label: widget.semanticLabel,
      child: result,
    );
  }
}

/// 嵌套状态层父级通信：子控件按下时通知最近的父状态层，
/// 避免「点行内按钮把整行也压暗」的叠加反馈。
class _SStateLayerParent extends InheritedWidget {
  const _SStateLayerParent({required this.state, required super.child});

  final _SStateLayerState state;

  @override
  bool updateShouldNotify(_SStateLayerParent oldWidget) =>
      state != oldWidget.state;

  static _SStateLayerState? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_SStateLayerParent>()?.state;
}

/// 只负责绘制状态覆盖层（供已有手势逻辑的控件显式驱动 pressed 状态）。
class SStateOverlay extends StatelessWidget {
  const SStateOverlay({
    super.key,
    required this.child,
    this.pressed = false,
    this.hovered = false,
    this.focused = false,
    this.borderRadius,
    this.stateColor,
    this.hoverColor,
    this.pressedColor,
    this.focusColor,
    this.duration = kStateLayerDuration,
    this.overlayPadding = EdgeInsets.zero,
  });

  final Widget child;
  final bool pressed;
  final bool hovered;
  final bool focused;
  final BorderRadius? borderRadius;
  final Color? stateColor;
  final Color? hoverColor;
  final Color? pressedColor;
  final Color? focusColor;
  final Duration duration;

  /// 覆盖层相对内容的内缩（如进度条只给轨道带叠按压色，不铺满整条高度）。
  final EdgeInsets overlayPadding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final base = stateColor ?? scheme.onSurface;
    final Color overlayColor;
    if (pressed) {
      overlayColor = pressedColor ?? base.withValues(alpha: kStatePressedAlpha);
    } else if (focused) {
      overlayColor = focusColor ?? base.withValues(alpha: kStateFocusAlpha);
    } else if (hovered) {
      overlayColor = hoverColor ?? base.withValues(alpha: kStateHoverAlpha);
    } else {
      overlayColor = Colors.transparent;
    }
    final radius = borderRadius ?? BorderRadius.zero;
    final d = animDuration(context, duration);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        child,
        Positioned.fill(
          child: Padding(
            padding: overlayPadding,
            child: IgnorePointer(
              child: ClipRRect(
                borderRadius: radius,
                child: TweenAnimationBuilder<Color?>(
                  tween: ColorTween(end: overlayColor),
                  duration: d,
                  curve: Curves.easeOut,
                  builder: (context, color, _) => ColoredBox(
                    key: kStateLayerOverlayKey,
                    color: color ?? Colors.transparent,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

BorderRadius _expandedRadius(BorderRadius? radius, double delta) {
  if (radius == null) return BorderRadius.circular(delta);
  Radius grow(Radius r) => Radius.circular(r.x + delta);
  return BorderRadius.only(
    topLeft: grow(radius.topLeft),
    topRight: grow(radius.topRight),
    bottomLeft: grow(radius.bottomLeft),
    bottomRight: grow(radius.bottomRight),
  );
}
