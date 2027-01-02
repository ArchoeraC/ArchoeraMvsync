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
        maxWidth: math.max(kWallMinContentWidth, _width - kWallContentInset),
        fontFamily: widget.fontFamily,
        fontWeight: widget.fontWeight,
        showTranslation: widget.showTranslation,
        showRomanization: widget.showRomanization,
        duet: _f.duet,
        viewportWidth: _width,
        maxLineScale: kWallMaxLineScale,
      ),
    );
    _f.timeline = _timeline;
    _f.geometry = _geometry;
    _motion.hardSet(0);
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

  void _retarget({required int anchor, required bool snap}) {
    if (snap) _motion.hardSet(_targetOffsetFor(anchor));
    _f.offset = _motion.value;
    _f.staticIdle = false;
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

    if (_dragging && !force) {
      _syncWindow();
      return true;
    }

    final seekSnap = _seekSnap;
    _seekSnap = false;
    final anchor = _dragging
        ? _browseAnchor
        : t.anchorAt(pos: pos, previous: _anchorIdx, seek: seekSnap);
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

    if (!_ever) {
      // 先定位到新视口，避免从首行一直测到播放位置。
      _motion.hardSet(_targetOffsetFor(anchor));
      _syncWindow();
      _user = _user.clamp(_userMin, _userMax);
    }
    final entering = _flyIn && widget.animate;
    if (entering) _motion.hardSet(_targetOffsetFor(anchor) + _height * 1.5);
    _flyIn = false;
    _retarget(
      anchor: anchor,
      snap: !entering && (snapNow || !widget.animate || !_ever),
    );
    _syncWindow();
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
    if (anchor < 0 || anchor >= g.length) return false;
    var measured = false;
    var (s, e) = g.visibleRange(
      offset: _motion.value,
      viewHeight: h,
      margin: margin,
    );
    // 只测当前视口附近。每次继续都至少有一行从估算变成实测。
    while (s < e) {
      final pivot = anchor.clamp(s, e - 1);
      final before = g.centers[pivot];
      if (!g.measureRange(s, e)) break;
      measured = true;
      // 上方新增折行会改变自然坐标，但不应带动当前屏幕上的歌词。
      _motion.hardSet(_motion.value + before - g.centers[pivot]);
      (s, e) = g.visibleRange(
        offset: _motion.value,
        viewHeight: h,
        margin: margin,
      );
    }
    _f.offset = _motion.value;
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
