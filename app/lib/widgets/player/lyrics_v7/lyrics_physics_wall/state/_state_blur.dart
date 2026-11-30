// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../lyrics_physics_wall.dart';

/// 非激活行失焦：档位解析、整层强度目标、逐行半径与悬停过渡。
///
/// 只含私有实现，字段仍由 [_AmllPhysicsWallState] 持有（同一 library 可见）。
extension _WallBlurParts on _AmllPhysicsWallState {
  /// 生效的失焦档位（不含悬停；悬停只压 [blurStrength] / 逐行目标为 0）。
  LyricsBlurMode get _blurModeResolved => resolveLyricsBlurMode(
    quality: widget.blurQuality,
    override: _debugModeOverride ?? lyricsBlurOverride,
    autoDegraded: _blurDegraded,
  );

  /// 把档位与整层强度同步到绘制上下文（每帧 build 都会调）。
  void _syncBlurMode() {
    _c.blurMode = _blurModeResolved;
    _c.blurStrength = _blurStrength;
  }

  /// 整层/轻量档的失焦强度目标：对应档位 + 未悬停 → 1，否则 0（平滑归零）。
  double _panelBlurTarget() {
    final m = _blurModeResolved;
    final wants = m == LyricsBlurMode.panel || m == LyricsBlurMode.lite;
    return wants && !_hovering && !_dragging ? 1.0 : 0.0;
  }

  /// 切歌时把视觉过渡态复位（否则新歌首行会带着上一首的淡入/缩放）。
  void _resetVisuals() {
    for (var i = 0; i < _fade.length; i++) {
      _fade[i] = 0;
    }
    for (var i = 0; i < _scale.length; i++) {
      _scale[i] = 1;
    }
    for (var i = 0; i < _blur.length; i++) {
      _blur[i] = 0;
    }
    _blurStrength = 0;
  }

  /// 失焦目标（px）：对齐 AMLL `resolveBlurLevel` —— **除高亮行外所有行都模糊**，
  /// 半径随距离增长（`1 + 距离`，上限 [kMaxBlurPx]）。
  ///
  /// 鼠标悬停在歌词区时一律为 0（对齐 AMLL `.amll-lyric-player:hover …
  /// filter: unset`）：方便用户悬停阅读/滚动，也避免模糊影响辨识。
  ///
  /// ⚠ 失焦是歌词区最主要的 raster 开销。默认档（整层 + 1/4 重采样）已经把它
  /// 压到 1 个离屏层；用户还可在设置里把 `amll.blurQuality` 设为流畅/画质/关闭，
  /// 弱机另有「连续掉帧自动关闭」兜底（见 [LyricsBlurQuality] / [LyricsBlurBudget]）。
  double _blurTargetFor(int i) {
    // 悬停或用户手动浏览时一律清晰——对齐 AMLL：`computeLineBlur` 在
    // `isUserScrolling` 时直接返回 0，滚动读词时不应有朦胧感。
    if (_hovering || _dragging) return 0;
    if (_blurModeResolved == LyricsBlurMode.off) return 0;
    final anchor = _anchorIdx;
    if (anchor < 0) return 0;
    final d = (i - anchor).abs();
    if (d == 0) return 0;
    return math.min(kMaxBlurPx, 1.0 + d);
  }

  /// 悬停状态变化：让失焦量平滑过渡到新目标（整层/逐行档一致）。
  ///
  /// 原实现直接吸附（对齐上游 `!important` 立即生效），但瞬切观感生硬、
  /// 「变清晰」的动效不明显。改为交给 [_animateVisuals] 按 [kBlurTau] 指数趋近，
  /// 模糊↔清晰有肉眼可辨的过渡（移出后重新失焦同样平滑）。
  void _setHovering(bool v) {
    if (_hovering == v) return;
    _hovering = v;
    // 整层强度进入过渡期：烘焙暂停，直到强度重新落定（D2a）。
    _c.blurStrengthSettled = false;
    // 整层档的强度归零/恢复要过渡，得把 ticker 拉起来（否则移出后停在 0）。
    _ensureTicker();
    _repaint.notify();
  }
}
