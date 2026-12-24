// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// `blur`：新旧封面双层交叉淡化，同时伴随模糊溶解。
library;

import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../../common/anim.dart';
import '../cover_transition.dart';

class BlurCoverTransition extends CoverTransition {
  const BlurCoverTransition();

  @override
  String get id => 'blur';

  @override
  Widget build(BuildContext context, CoverTransitionContext c) =>
      _BlurSwitcher(switchKey: c.coverKey, child: c.child);
}

class _BlurSwitcher extends StatefulWidget {
  const _BlurSwitcher({required this.switchKey, required this.child});

  final Object switchKey;
  final Widget child;

  @override
  State<_BlurSwitcher> createState() => _BlurSwitcherState();
}

class _BlurSwitcherState extends State<_BlurSwitcher>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  Widget _shown = const SizedBox.shrink();
  Widget? _outgoing;
  Object? _outgoingKey;

  @override
  void initState() {
    super.initState();
    _shown = widget.child;
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
    )..addStatusListener(_onStatus);
  }

  @override
  void didUpdateWidget(_BlurSwitcher old) {
    super.didUpdateWidget(old);
    if (widget.switchKey == old.switchKey) return;
    _ctrl.stop();
    if (noAnim(context)) {
      _outgoing = null;
      _outgoingKey = null;
      _shown = widget.child;
      return;
    }
    _outgoing = _shown;
    _outgoingKey = old.switchKey;
    _shown = widget.child;
    _ctrl.duration = animDuration(context, const Duration(milliseconds: 420));
    _ctrl.forward(from: 0);
  }

  void _onStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed || _outgoing == null) return;
    setState(() {
      _outgoing = null;
      _outgoingKey = null;
      _shown = widget.child;
    });
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, _) {
        final t = Curves.easeInOutCubic.transform(_ctrl.value);
        final outgoing = _outgoing;
        final sigma = (1 - t) * 14;
        Widget layer(Widget child, double opacity) {
          final faded = Opacity(opacity: opacity.clamp(0.0, 1.0), child: child);
          if (sigma < 0.05) return faded;
          return ImageFiltered(
            imageFilter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
            child: faded,
          );
        }

        return Stack(
          alignment: Alignment.center,
          fit: StackFit.passthrough,
          clipBehavior: Clip.none,
          children: [
            if (outgoing != null)
              layer(
                KeyedSubtree(
                  key: ValueKey(_outgoingKey),
                  child: outgoing,
                ),
                1 - t,
              ),
            layer(
              KeyedSubtree(key: ValueKey(widget.switchKey), child: _shown),
              outgoing == null ? 1 : t,
            ),
          ],
        );
      },
    );
  }
}
