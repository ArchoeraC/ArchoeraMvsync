// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyrics_wall_next.dart';

/// 帧推进：失焦帧预算记账、ticker 保活、逐行运动与过渡态积分。
///
/// 方法都是同一个 [LyricsWallNextState] 的成员（扩展只为跨 part 拆文件），
/// 字段仍由 State 持有（同一 library 可见）。
extension _WallTickParts on LyricsWallNextState {
  // ---- 帧耗时与自动降级 ---------------------------------------------------

  void _noteFrame({required double rasterMs, required double uiMs}) {
    if (wallBlurOverride != null || _blurDegraded) return;
    if (widget.blurQuality != WallBlurQuality.auto) return;
    if (!_ticker.isActive) return;
    if (_blurBudget.onFrame(rasterMs, uiMs: uiMs)) {
      _blurDegraded = true;
      _blurBudget.reset();
      _syncStyle();
      _ensureTicker();
      _repaint.notify();
    }
  }

  // ---- Ticker -------------------------------------------------------------

  void _ensureTicker() {
    if (_ticker.isActive || !widget.animate) return;
    _lastUs = 0;
    _ticker.start();
  }

  void _tick(Duration elapsed) {
    if (!mounted) return;
    final us = elapsed.inMicroseconds;
    if (_lastUs == 0) {
      _lastUs = us;
      return;
    }
    var dt = (us - _lastUs) / 1000000.0;
    _lastUs = us;
    if (dt <= 0) return;
    if (dt > 0.1) dt = 0.1;
    if (dt < 0.0005) return;

    var moving = false;
    var springsMoved = false;
    if (_clock.isRunning) {
      _clock.tick(dt);
      if (_syncTimeline()) moving = true;
      moving = true;
    }
    if (_motion.update(dt, from: _winStart, to: _winEnd)) {
      springsMoved = true;
      moving = true;
    }
    if (_geometry != null && _anchorIdx >= 0) {
      _f.offset = _motion.offsetFor(_geometry!.centers, _anchorIdx);
    }
    if (_syncWindow()) moving = true;
    final visualsMoved = _f.visuals.step(
      dt: dt,
      from: _winStart,
      to: _winEnd,
      active: _f.active,
      blurTarget: _blurTargetFor,
      animate: widget.animate,
    );
    if (visualsMoved) moving = true;
    final blurTarget = _panelBlurTarget();
    final blurMoved = _blurStrength.step(blurTarget, dt, kWallBlurTau);
    if (blurMoved) moving = true;
    _f.blurStrength = _blurStrength.value;
    _f.blurMode = _blurModeResolved;

    // 静态层是否静止：与 ticker 保活正交——播放中时钟常开，但整墙早已
    // 停驻，稳态帧仍可用于烘焙贴图（见 wall_bake.dart）。
    final wasIdle = _f.staticIdle;
    _f.staticIdle = !springsMoved && !visualsMoved;
    _f.blurStrengthSettled = !blurMoved && _f.blurStrength == blurTarget;

    final sweeping = _clock.isRunning && _sweepActive();
    if (!moving && !sweeping && !_clock.isRunning) _ticker.stop();
    if (moving || sweeping) {
      _repaint.notify();
    } else if (!wasIdle) {
      // 收敛帧：动画刚停，补一次重绘，让 painter 在「静止 + 无过渡」
      // 状态下进入烘焙稳态（此后不再有 ticker 驱动）。
      _repaint.notify();
    }
  }

  bool _sweepActive() {
    final active = _f.active;
    if (active < 0 || active >= widget.groups.length) return false;
    final g = widget.groups[active];
    if (_clock.valueMs < g.original.timeMs) return false;
    return WallTimeline.hasRealWordTiming(g.fragments) ||
        (widget.showTranslation &&
            WallTimeline.hasRealWordTiming(g.translationFragments)) ||
        (widget.showRomanization &&
            WallTimeline.hasRealWordTiming(g.romajiFragments));
  }
}
