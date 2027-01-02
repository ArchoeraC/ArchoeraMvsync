// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 整墙偏移与可见行的视觉过渡。
library;

import 'dart:math' as math;

import 'wall_tuning.dart';

/// 可见行的淡入/失焦过渡。
class WallVisuals {
  final Map<int, double> _fade = <int, double>{};
  final Map<int, double> _blur = <int, double>{};

  double fadeAt(int index) => _fade[index] ?? 0;
  double blurAt(int index) => _blur[index] ?? 0;

  /// 激活行的轻微放大（以及可选的未激活行缩小）由淡入进度直接推导。
  double scaleAt(int index, {required bool enableScale}) {
    final fade = fadeAt(index);
    final idle = enableScale ? 1 - (1 - fade) * 0.03 : 1.0;
    return idle * (1 + kWallActiveScaleBoost * fade);
  }

  void clear() {
    _fade.clear();
    _blur.clear();
  }

  /// 把窗口内尚未建立过渡态的行吸附到目标值。
  ///
  /// 暂停/首帧时 ticker 可能不跑，必须由状态层在窗口变化后调用，否则
  /// 新进入窗口的激活行会停在 fade=0。
  bool ensureRange({
    required int from,
    required int to,
    required int active,
    required double Function(int index) blurTarget,
  }) {
    _pruneOutside(from, to);
    var changed = false;
    for (var i = from; i < to; i++) {
      if (_fade.containsKey(i)) continue;
      _fade[i] = i == active ? 1.0 : 0.0;
      _blur[i] = blurTarget(i);
      changed = true;
    }
    return changed;
  }

  /// 推进 [from, to) 的视觉过渡；返回本帧是否有可见变化。
  ///
  /// 新进入窗口的行直接吸附到目标值（它们本来就在视野边缘，突然出现
  /// 的淡入/失焦过渡没有意义）；已在窗口内的行按指数曲线靠拢。
  bool step({
    required double dt,
    required int from,
    required int to,
    required int active,
    required double Function(int index) blurTarget,
    required bool animate,
  }) {
    final lo = math.max(0, from);
    final hi = math.max(lo, to);
    _pruneOutside(lo, hi);

    var changed = false;
    for (var i = lo; i < hi; i++) {
      final fadeTo = i == active ? 1.0 : 0.0;
      final blurTo = blurTarget(i);
      final oldFade = _fade[i];
      final oldBlur = _blur[i];

      if (!animate || oldFade == null || oldBlur == null) {
        _fade[i] = fadeTo;
        _blur[i] = blurTo;
        if (oldFade != fadeTo || oldBlur != blurTo) changed = true;
        continue;
      }

      final fadeTau = fadeTo > oldFade
          ? kWallActivateTauIn
          : kWallActivateTauOut;
      final nextFade = _approach(oldFade, fadeTo, dt, fadeTau);
      final nextBlur = _approach(oldBlur, blurTo, dt, kWallBlurTau);
      if ((nextFade - oldFade).abs() > 1e-4 ||
          (nextBlur - oldBlur).abs() > 1e-4) {
        changed = true;
      }
      _fade[i] = nextFade;
      _blur[i] = nextBlur;
    }
    return changed;
  }

  void _pruneOutside(int from, int to) {
    _fade.removeWhere((k, _) => k < from || k >= to);
    _blur.removeWhere((k, _) => k < from || k >= to);
  }

  static double _approach(double value, double target, double dt, double tau) {
    if (tau <= 0) return target;
    final k = 1 - math.exp(-dt / tau);
    final next = value + (target - value) * k;
    if ((next - target).abs() < 0.002) return target;
    return next;
  }
}

/// 单个标量的指数平滑（整层失焦强度等）。
class WallSmoother {
  WallSmoother({double initial = 0}) : _value = initial;

  double _value;
  double get value => _value;

  bool step(double target, double dt, double tau) {
    final next = WallVisuals._approach(_value, target, dt, tau);
    final changed = (next - _value).abs() > 1e-4;
    _value = next;
    return changed;
  }

  void hardSet(double value) => _value = value;
}
