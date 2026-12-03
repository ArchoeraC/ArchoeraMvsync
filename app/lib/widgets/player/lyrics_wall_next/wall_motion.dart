// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 歌词墙运动层：**逐行弹簧 + 锚点先行级联**。
///
/// 与旧实现的差异：不再让整墙共用一个滚动偏移。每行各自持有一条
/// [Spring1D]，换行时**高亮行最先起步**，其余行按距锚点的远近向外扩散
/// 延迟——观感是「高亮行先到位，再把上下行带过去」，比自上而下的级联
/// 更快、也更有被高亮行带动/挤压的感觉。
///
/// 可见窗口外的行直接停驻到目标，不参与每帧求解；淡入/失焦/缩放仍由
/// [WallVisuals] 只在窗口内维护。
library;

import 'dart:math' as math;

import '../../../utils/spring.dart';
import 'wall_tuning.dart';

/// 逐行纵向运动。
class WallLineMotion {
  final List<Spring1D> _springs = <Spring1D>[];

  /// 每行当前屏幕中心 y（与 [Spring1D.current] 同步）。
  final List<double> y = <double>[];

  int get length => y.length;

  /// 重建为 [centers] 的初始布局（切歌 / 尺寸变化）。
  void reset({required List<double> centers, required double offset}) {
    _springs.clear();
    y.clear();
    for (final c in centers) {
      final spring = Spring1D(initialPosition: c + offset);
      _springs.add(spring);
      y.add(spring.current);
    }
  }

  /// 所有行立即落到 `centers[i] + offset`（seek / 首帧 / 关闭动画）。
  void hardSetAll({required List<double> centers, required double offset}) {
    if (length != centers.length) reset(centers: centers, offset: offset);
    for (var i = 0; i < centers.length; i++) {
      final target = centers[i] + offset;
      _springs[i].hardSet(target);
      y[i] = target;
    }
  }

  /// 按「锚点先行」的级联规则设置目标。
  ///
  /// [cascade] 为 true 时，锚点行延迟 0，其余行的延迟 = 距锚点行数 ×
  /// [kWallCascadeStepMs]（最多 [kWallCascadeMaxSteps] 步），因此高亮行先
  /// 到位，上下行同时向外扩散；窗口外的行直接停驻到目标。
  void setTargets({
    required List<double> centers,
    required double targetOffset,
    required int anchor,
    required int from,
    required int to,
    required SpringParams params,
    required bool cascade,
  }) {
    if (length != centers.length) reset(centers: centers, offset: targetOffset);
    final step = cascade ? kWallCascadeStepMs : 0.0;
    final hi = centers.length;
    for (var i = 0; i < hi; i++) {
      final target = centers[i] + targetOffset;
      final spring = _springs[i];
      if (i < from || i >= to) {
        spring.park(target);
        y[i] = spring.current;
        continue;
      }
      final distance = (i - anchor).abs();
      final delay = step * math.min(distance, kWallCascadeMaxSteps);
      spring.params = params;
      spring.setTarget(target, delayMs: delay);
      y[i] = spring.current;
    }
  }

  /// 推进窗口内弹簧；返回本帧是否发生位移。
  bool update(double dt, {required int from, required int to}) {
    var moved = false;
    final lo = math.max(0, from);
    final hi = math.min(to, _springs.length);
    for (var i = lo; i < hi; i++) {
      final spring = _springs[i];
      if (spring.arrived()) continue;
      y[i] = spring.update(dt);
      moved = true;
    }
    return moved;
  }

  /// 锚点行相对自然中心的偏移（等价于旧实现的整墙 `offset`，供诊断/窗口用）。
  double offsetFor(List<double> centers, int anchor) {
    if (anchor < 0 || anchor >= centers.length || anchor >= y.length) return 0;
    return y[anchor] - centers[anchor];
  }

  /// 锚点行的当前速度（诊断用）。
  double velocityFor(int anchor) {
    if (anchor < 0 || anchor >= _springs.length) return 0;
    return _springs[anchor].velocity;
  }

  bool get moving => _springs.any((s) => !s.arrived());

  void clear() {
    _springs.clear();
    y.clear();
  }
}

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

  /// 激活行把相邻行轻轻推开的绘制偏移。
  ///
  /// 只有激活 / 正在过渡的行（`fade > 0`）贡献；随距离指数衰减，避免整墙
  /// 一起挪动。返回值加在行中心 y 上，仅影响绘制与点击命中，不改布局。
  double pushOffsetAt(int index) {
    var push = 0.0;
    _fade.forEach((other, fade) {
      if (fade <= 0.002 || other == index) return;
      final d = index - other;
      final dist = d.abs();
      push += d.sign * kWallActivePushPx * fade * math.exp(-(dist - 1) / 1.2);
    });
    return push;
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
