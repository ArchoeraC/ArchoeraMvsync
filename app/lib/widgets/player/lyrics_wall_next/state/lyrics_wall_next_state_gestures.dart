// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyrics_wall_next.dart';

/// 用户浏览：拖动/滚轮偏移、回弹定时器、悬停与点击 seek。
///
/// 方法都是同一个 [LyricsWallNextState] 的成员（扩展只为跨 part 拆文件），
/// 字段仍由 State 持有（同一 library 可见）。
extension _WallGestureParts on LyricsWallNextState {
  // ---- 用户浏览 -----------------------------------------------------------

  int get _browseAnchor =>
      (_anchorIdx >= 0 && _geometry != null && _anchorIdx < _geometry!.length)
      ? _anchorIdx
      : 0;

  double get _userMax {
    final c = _geometry?.centers;
    if (c == null || c.isEmpty) return 0;
    return c[_browseAnchor] - c.first;
  }

  double get _userMin {
    final c = _geometry?.centers;
    if (c == null || c.isEmpty) return 0;
    return c[_browseAnchor] - c.last;
  }

  void _beginUserScroll() {
    _dragging = true;
    _f.userScrolling = true;
    _f.staticIdle = false;
    _userReset?.cancel();
    _ensureTicker();
  }

  void _pushUserTargets({bool snap = false}) {
    final g = _geometry;
    if (g == null || g.length == 0 || _anchorIdx < 0) return;
    final target = g.targetOffset(_anchorIdx, _height, _f.align) + _user;
    _f.staticIdle = false;
    if (snap || !widget.animate) {
      _motion.hardSet(target);
    } else {
      _motion.setTarget(target, _params);
    }
    _ensureTicker();
    _repaint.notify();
  }

  void _armUserReset() {
    _userReset?.cancel();
    _userReset = Timer(const Duration(milliseconds: 5000), () {
      if (!mounted) return;
      _user = 0;
      _dragging = false;
      _f.userScrolling = false;
      _syncTimeline(force: true);
      _ensureTicker();
      _repaint.notify();
    });
  }

  void _seekAt(double y) {
    final g = _geometry;
    if (g == null || g.length == 0) return;
    var best = 0;
    var bestDist = double.infinity;
    for (var i = 0; i < g.length; i++) {
      final d = (y - (g.centers[i] + _motion.offset)).abs();
      if (d < bestDist) {
        bestDist = d;
        best = i;
      }
    }
    _userReset?.cancel();
    _user = 0;
    _dragging = false;
    _f.userScrolling = false;
    _pushUserTargets();
    widget.onSeek(widget.groups[best].original.timeMs);
  }

  void _setHovering(bool value) {
    if (_hovering == value) return;
    _hovering = value;
    _f.staticIdle = false;
    _f.blurStrengthSettled = false;
    _ensureTicker();
    _repaint.notify();
  }
}
