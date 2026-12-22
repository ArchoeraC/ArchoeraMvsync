// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyrics_wall.dart';

/// 布局与时间轴：行高实测、可见窗口、锚点与滚动目标。
///
/// 方法都是同一个 [LyricsWallState] 的成员（扩展只为跨 part 拆文件），
/// 字段仍由 State 持有（同一 library 可见）。
extension _WallLayoutParts on LyricsWallState {
  // ---- 布局与时间轴 -------------------------------------------------------

  void _rebuildMetrics() {
    _f.clearCaches();
    _visualsClear();
    _f.groups = widget.groups;
    _f.duet = LyricsDuetPlan.fromGroups(
      widget.groups,
      enableMixed: widget.duetMix,
    );
    _timeline = WallTimeline.build(widget.groups);
    _geometry = WallGeometry(
      groups: widget.groups,
      style: WallGeometryStyle(
        fontSize: widget.fontSize,
        maxWidth: math.max(40.0, _width - 24),
        fontFamily: widget.fontFamily,
        fontWeight: widget.fontWeight,
        showTranslation: widget.showTranslation,
        showRomanization: widget.showRomanization,
        duet: _f.duet,
        viewportWidth: _width,
      ),
    );
    _f.timeline = _timeline;
    _f.geometry = _geometry;
    // 逐行运动状态按自然中心重建；具体目标由 _syncTimeline 下发。
    _motion.reset(centers: _geometry!.centers, offset: 0);
    _f.y = _motion.y;
    _f.offset = 0;
    _winStart = 0;
    _winEnd = 0;
    _f.winStart = 0;
    _f.winEnd = 0;
    _metricsDirty = false;
  }

  void _visualsClear() => _f.visuals.clear();

  /// 锚点行对齐到视口比例所需的滚动偏移（含用户浏览偏移）。
  double _targetOffsetFor(int anchor) =>
      _geometry!.targetOffset(anchor, _height, _f.align) + _user;

  /// 把目标下发给逐行跟随器。
  ///
  /// [cascade] 为 true 时按级联规则逐行延迟；[snap] 为 true
  /// 时全部立即到位（seek / 首帧 / 关闭动画 / 拖拽跟随）。
  void _retarget({
    required int anchor,
    required bool cascade,
    required bool snap,
    bool preserveDelays = false,
  }) {
    final g = _geometry;
    if (g == null || anchor < 0 || anchor >= g.length) return;
    final target = _targetOffsetFor(anchor);
    if (snap) {
      _motion.hardSetAll(centers: g.centers, offset: target);
    } else {
      final shift = (target - _motion.offsetFor(g.centers, anchor)).abs();
      final step = cascade
          ? wallCascadeStepMs(
              shiftPx: shift,
              visualGapPx: _visualGapPx(g),
              tau: _follow.tau,
            )
          : 0.0;
      _motion.setTargets(
        centers: g.centers,
        targetOffset: target,
        anchor: anchor,
        from: _winStart,
        to: _winEnd,
        tuning: _follow,
        cascade: cascade,
        cascadeStepMs: step,
        preserveDelays: preserveDelays,
      );
    }
    _f.offset = _motion.offsetFor(g.centers, anchor);
    _f.staticIdle = false;
  }

  /// 可见窗口内的最小视觉行距（相邻中心距 − 两侧半高）。
  ///
  /// 背景人声行的间隙只有 0.4×，用窗口内最小值做级联步长的安全预算，
  /// 避免只按主行行距估算时把辅词行压到重叠。
  double _visualGapPx(WallGeometry g) {
    final lo = math.max(0, _winStart);
    final hi = math.min(g.length, _winEnd);
    var minGap = double.infinity;
    for (var i = math.max(1, lo); i < hi; i++) {
      final gap =
          g.centers[i] -
          g.centers[i - 1] -
          (g.heights[i] + g.heights[i - 1]) / 2;
      if (gap < minGap) minGap = gap;
    }
    return minGap.isFinite && minGap > 0 ? minGap : widget.fontSize;
  }

  /// 同步时间轴状态并重设滚动目标；返回是否改变。
  bool _syncTimeline({bool force = false, bool snapNow = false}) {
    final t = _timeline;
    final g = _geometry;
    if (t == null || g == null || g.length == 0) {
      _f.active = -1;
      _f.anchor = -1;
      return false;
    }
    final pos = _clock.valueMs;
    _f.positionMs = pos;

    var interlude = t.interludeAt(pos);
    var active = interlude >= 0
        ? -1
        : t.highlightAt(pos, wordSweep: widget.wordSweep);
    if (interlude >= 0) {
      final early = t.highlightAt(pos, wordSweep: widget.wordSweep);
      if (early >= 0) {
        interlude = -1;
        active = early;
      }
    }
    _f.active = active;
    _f.userScrolling = _dragging;

    if (_dragging) {
      _syncWindow();
      return true;
    }

    final seekSnap = _seekSnap;
    _seekSnap = false;
    final anchor = t.anchorAt(pos: pos, previous: _anchorIdx, seek: seekSnap);
    if (anchor < 0) return false;
    _f.anchor = anchor;

    final oldAnchor = _anchorIdx;
    final changed = anchor != oldAnchor || !_ever || force;
    _anchorIdx = anchor;
    if (!changed) return false;

    _follow = resolveWallFollow(
      preset: _preset,
      seeking: seekSnap,
      interlude: interlude >= 0,
      intervalMs:
          t.gapMs(anchor, forward: false) ??
          t.gapMs(anchor, forward: true) ??
          t.intervalMs(anchor),
      endOfSong: t.lastSungEndMs > 0 && pos >= t.lastSungEndMs,
      shiftPx: oldAnchor >= 0 && oldAnchor < g.length
          ? (g.centers[anchor] - g.centers[oldAnchor]).abs()
          : 0,
      viewH: _height,
    );

    // 先定窗口并实测：测量会改变中心，必须在算目标前完成。
    _syncWindow();

    if (_flyIn) {
      final target = _targetOffsetFor(anchor);
      final from = target + (_height > 0 ? _height : 400.0) * 1.5;
      _motion.hardSetAll(centers: g.centers, offset: from);
      _retarget(anchor: anchor, cascade: false, snap: false);
      _flyIn = false;
    } else if (seekSnap || snapNow || !widget.animate || !_ever) {
      _retarget(anchor: anchor, cascade: false, snap: true);
    } else {
      // 正常播放推进：高亮行先行，其余行按距锚点向外扩散。
      _retarget(anchor: anchor, cascade: true, snap: false);
    }
    _ever = true;
    _ensureTicker();
    return true;
  }

  /// 重算可见窗口并按需实测；返回是否有行高变化。
  bool _syncWindow() {
    final g = _geometry;
    if (g == null || g.length == 0) {
      _winStart = 0;
      _winEnd = 0;
      return false;
    }
    final h = _height > 0 ? _height : 400.0;
    final margin = math.max(h * kWallWindowMarginRatio, kWallWindowMarginMinPx);
    final anchor = _anchorIdx;
    // 窗口按「目标位置 ∪ 当前位置」取并集：飞入/换行途中当前位姿可能仍在
    // 屏外，若只看当前 offset 会把整个窗口算空、行被停驻后不再推进。
    final offsets = <double>{};
    if (anchor >= 0 && anchor < g.length) {
      offsets.add(_targetOffsetFor(anchor));
      offsets.add(_motion.offsetFor(g.centers, anchor));
    } else {
      offsets.add(0);
    }
    var s = g.length;
    var e = 0;
    for (final offset in offsets) {
      final r = g.visibleRange(offset: offset, viewHeight: h, margin: margin);
      if (r.$1 < s) s = r.$1;
      if (r.$2 > e) e = r.$2;
    }
    if (e < s) e = s;
    final measured = g.measureRange(s, e);
    if (measured) {
      if (widget.animate) _f.staticIdle = false;
      final offsetAfter = anchor >= 0 && anchor < g.length
          ? _motion.offsetFor(g.centers, anchor)
          : 0.0;
      final r = g.visibleRange(
        offset: offsetAfter,
        viewHeight: h,
        margin: margin,
      );
      s = math.min(s, r.$1);
      e = math.max(e, r.$2);
      if (anchor >= 0 && anchor < g.length) {
        // 行高变化后只更新目标，保留换行级联相位；否则测量会清零延迟，
        // 长行换行时挤压效果整段消失。
        _retarget(
          anchor: anchor,
          cascade: false,
          snap: !widget.animate,
          preserveDelays: true,
        );
      }
    }
    _winStart = s;
    _winEnd = e;
    _f.winStart = s;
    _f.winEnd = e;
    _f.visuals.ensureRange(
      from: s,
      to: e,
      active: _f.active,
      blurTarget: _blurTargetFor,
    );
    return measured;
  }
}
