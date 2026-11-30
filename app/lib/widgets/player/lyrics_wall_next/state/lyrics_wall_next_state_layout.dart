// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyrics_wall_next.dart';

/// 布局与时间轴：行高实测、可见窗口、锚点与滚动目标。
///
/// 方法都是同一个 [LyricsWallNextState] 的成员（扩展只为跨 part 拆文件），
/// 字段仍由 State 持有（同一 library 可见）。
extension _WallLayoutParts on LyricsWallNextState {
  // ---- 布局与时间轴 -------------------------------------------------------

  void _rebuildMetrics() {
    _f.clearCaches();
    _visualsClear();
    _f.groups = widget.groups;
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
      ),
    );
    _f.timeline = _timeline;
    _f.geometry = _geometry;
    _winStart = 0;
    _winEnd = 0;
    _f.winStart = 0;
    _f.winEnd = 0;
    _metricsDirty = false;
  }

  void _visualsClear() => _f.visuals.clear();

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

    _params = resolveWallSpring(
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

    final target = g.targetOffset(anchor, _height, _f.align) + _user;
    if (widget.animate) _f.staticIdle = false;
    if (_flyIn) {
      final from = target + (_height > 0 ? _height : 400.0) * 1.5;
      _motion.hardSet(from);
      _motion.setTarget(target, _params);
      _flyIn = false;
    } else if (seekSnap || snapNow || !widget.animate || !_ever) {
      _motion.hardSet(target);
    } else {
      _motion.setTarget(target, _params);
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
    var (s, e) = g.visibleRange(
      offset: _motion.offset,
      viewHeight: h,
      margin: margin,
    );
    final measured = g.measureRange(s, e);
    if (measured) {
      if (widget.animate) _f.staticIdle = false;
      (s, e) = g.visibleRange(
        offset: _motion.offset,
        viewHeight: h,
        margin: margin,
      );
      if (_anchorIdx >= 0 && _anchorIdx < g.length) {
        final target = g.targetOffset(_anchorIdx, h, _f.align) + _user;
        if (widget.animate && !_seekSnap) {
          _motion.setTarget(target, _params);
        } else {
          _motion.hardSet(target);
        }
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
