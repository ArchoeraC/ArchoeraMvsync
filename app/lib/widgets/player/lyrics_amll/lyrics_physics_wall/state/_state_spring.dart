// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../lyrics_physics_wall.dart';

/// 行纵向弹簧：参数解析、级联间隔判定与「高速换行 → 整墙刚性滚动」。
///
/// 只含私有实现，字段仍由 [_AmllPhysicsWallState] 持有（同一 library 可见）。
extension _WallSpringParts on _AmllPhysicsWallState {
  /// 是否使用 AMLL 自适应弹簧策略（预设为 `default` 时）。
  bool get _usePolicy => widget.springPreset == kDefaultSpringPreset;

  /// 解算当前应使用的行弹簧参数。
  /// 第 [index] 行与上一行的时间间隔（毫秒）；首行/越界返回 null（无间隔）。
  int? _lineIntervalMs(int index) {
    final g = widget.groups;
    if (index <= 0 || index >= g.length) return null;
    return g[index].original.timeMs - g[index - 1].original.timeMs;
  }

  /// 跳过背景人声行后的相邻行间隔（毫秒；同刻行返回 null）。
  ///
  /// [forward] 为真取「本行 → 下一条非背景行」，否则取「上一条非背景行 → 本行」。
  /// 背景人声行与主行同刻，直接按相邻下标算会得到 0ms 的假「高速」。
  int? _lineGapMs(int index, {required bool forward}) {
    final g = widget.groups;
    if (index < 0 || index >= g.length) return null;
    final base = g[index].original.timeMs;
    if (forward) {
      for (var j = index + 1; j < g.length; j++) {
        if (g[j].isBG) continue;
        final gap = g[j].original.timeMs - base;
        return gap > 0 ? gap : null;
      }
    } else {
      for (var j = index - 1; j >= 0; j--) {
        if (g[j].isBG) continue;
        final gap = base - g[j].original.timeMs;
        return gap > 0 ? gap : null;
      }
    }
    return null;
  }

  /// 当前锚点是否处在高速换行段（带迟滞：≤[kFastLineChangeEnterMs] 进入，
  /// 当前行与下一行都 >[kFastLineChangeExitMs] 才退出）。
  ///
  /// 同时看「下一行」间隔：进入密集段的第一行时，本行与上一行的间隔可能
  /// 仍是前一段的长间隙，只看本行会晚一行才降级，第一下仍会抖。
  bool _isFastLineChange(int anchor) {
    final current = _lineGapMs(anchor, forward: false);
    final next = _lineGapMs(anchor, forward: true);
    if (!_glide) {
      return (current != null && current <= kFastLineChangeEnterMs) ||
          (next != null && next <= kFastLineChangeEnterMs);
    }
    final currentSlow = current == null || current > kFastLineChangeExitMs;
    final nextSlow = next == null || next > kFastLineChangeExitMs;
    return !(currentSlow && nextSlow);
  }

  /// 刚性滚动模式下，锚点行对齐到 [LyricsPhysicsWall] 视口比例所需的
  /// **共享偏移**：`y_i = center_i + offset`。
  double _glideTargetOffset(int anchor) {
    final centers = _c.centers;
    if (centers.isEmpty) return 0;
    final h = _c.h > 0 ? _c.h : 400.0;
    return h * _c.align - centers[anchor];
  }

  /// 把所有窗口内行按同一个偏移重新定位（刚性滚动）。
  void _applyGlide(double offset) {
    final centers = _c.centers;
    if (centers.isEmpty) return;
    final we = math.min(_winEnd, centers.length);
    for (var i = _winStart; i < we; i++) {
      _c.y[i] = centers[i] + offset + _user;
    }
  }

  /// 进入刚性滚动（[initial] 为真时从锚点行的当前位姿起步，保证不跳变）。
  void _enterGlide(int anchor, int oldAnchor, {required bool initial}) {
    _glide = true;
    _glideExitPending = false;
    _c.staticIdle = false;
    _glideSpring.params = _resolveSpringParams(
      seeking: false,
      interludeActive: false,
    );
    if (initial) {
      final centers = _c.centers;
      final old = (oldAnchor >= 0 && oldAnchor < centers.length)
          ? oldAnchor
          : anchor;
      // 用旧锚点行当前所在位置反推偏移：进入瞬间整墙保持原样，
      // 下一步才由共享弹簧把新锚点送到对齐位置。
      final start = _c.y[old] - centers[old] - _user;
      _glideSpring.hardSet(start);
    }
    _glideSpring.setTarget(_glideTargetOffset(anchor));
    _applyGlide(_glideSpring.current);
    _ensureTicker();
  }

  /// 交回逐行弹簧：各行从当前刚性位置停驻，下一次换行重新按普通路径走。
  ///
  /// 只在共享弹簧收敛后调用（退出阈值 > 进入阈值，通常有足够时间），
  /// 因此不会产生速度突变；用户拖拽 / seek 等交互允许立即交回。
  void _finishGlide() {
    if (!_glide) return;
    _glide = false;
    _glideExitPending = false;
    final n = math.min(_c.y.length, _y.length);
    for (var i = 0; i < n; i++) {
      _y[i].park(_c.y[i]);
    }
  }

  SpringParams _resolveSpringParams({
    required bool seeking,
    required bool interludeActive,
  }) {
    if (!_usePolicy) {
      return kSpringPresets[widget.springPreset] ?? kSpringPresets['smooth']!;
    }
    final groups = widget.groups;
    final interval = _lineIntervalMs(_anchorIdx);
    final pos = _clock.valueMs;
    var endOfSong = false;
    if (groups.isNotEmpty) {
      final last = groups.last;
      final lastEnd = last.endMs ?? last.original.timeMs + 4000;
      endOfSong = pos >= lastEnd;
    }
    return resolvePosYSpringPolicy(
      seeking: seeking,
      interludeActive: interludeActive,
      intervalMs: interval,
      endOfSong: endOfSong,
    );
  }
}
