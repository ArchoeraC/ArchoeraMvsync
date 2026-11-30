// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyrics_wall_next.dart';

/// 样式与失焦档位：把 widget 参数落到 [WallFrame]，并解析每行的失焦目标。
///
/// 方法都是同一个 [LyricsWallNextState] 的成员（扩展只为跨 part 拆文件），
/// 字段仍由 State 持有（同一 library 可见）。
extension _WallStyleParts on LyricsWallNextState {
  void _syncStyle() {
    // 每次同步样式都重新绑定：热重载会保留旧 State，initState 不会重跑，
    // 只在 initState 绑定会让旧实例的 painter 永远读 offset=0（歌词停在顶部、
    // 滚轮/拖拽看起来没反应）。
    _f.motion = _motion;
    _f.fontSize = widget.fontSize;
    _f.fontFamily = widget.fontFamily;
    _f.fontWeight = widget.fontWeight;
    _f.played = widget.playedColor;
    _f.unplayed = widget.unplayedColor;
    _f.inactiveAlpha = widget.inactiveAlpha;
    _f.align = widget.alignFraction;
    _f.wordSweep = widget.wordSweep;
    _f.hidePassed = widget.hidePassed;
    _f.showTranslation = widget.showTranslation;
    _f.showRomanization = widget.showRomanization;
    _f.enableScale = widget.enableScale;
    _f.textAlign = widget.textAlign;
    _f.edgeFade = widget.edgeFade;
    _f.wordFadeWidth = widget.wordFadeWidth;
    _f.blurMode = _blurModeResolved;
    if (!widget.animate) {
      // 性能模式没有 ticker，失焦强度必须直接落位。
      _blurStrength.hardSet(_panelBlurTarget());
      _f.staticIdle = true;
      _f.blurStrengthSettled = true;
    }
    _f.blurStrength = _blurStrength.value;
  }

  WallBlurMode get _blurModeResolved => resolveWallBlurMode(
    quality: widget.blurQuality,
    override: _debugModeOverride ?? wallBlurOverride,
    autoDegraded: _blurDegraded,
  );

  double _panelBlurTarget() {
    final m = _blurModeResolved;
    final wants = m == WallBlurMode.panel || m == WallBlurMode.lite;
    return wants && !_hovering && !_dragging ? 1.0 : 0.0;
  }

  double _blurTargetFor(int index) {
    if (_hovering || _dragging) return 0;
    if (_blurModeResolved == WallBlurMode.off) return 0;
    if (_anchorIdx < 0) return 0;
    final d = (index - _anchorIdx).abs();
    if (d == 0) return 0;
    return math.min(kWallMaxBlurPx, 1.0 + d);
  }
}
