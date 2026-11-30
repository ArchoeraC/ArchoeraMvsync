// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../lyrics_physics_wall.dart';

/// 每帧推进：失焦帧预算记账、ticker 保活、弹簧与过渡态积分。
///
/// 只含私有实现，字段仍由 [_AmllPhysicsWallState] 持有（同一 library 可见）。
extension _WallTickParts on _AmllPhysicsWallState {
  /// 记一帧光栅/UI 耗时；连续超预算就把失焦降级成 off 并 latch。
  void _noteFrame({required double rasterMs, required double uiMs}) {
    // 显式指定档位（诊断 A/B）时不自动降级，否则没法对比。
    if (lyricsBlurOverride != null || _blurDegraded) return;
    // 用户显式选了档位就照他选的来，不自动降级。
    if (widget.blurQuality != LyricsBlurQuality.auto) return;
    if (!_ticker.isActive) return;
    if (_blurBudget.onFrame(rasterMs, uiMs: uiMs)) {
      _blurDegraded = true;
      _blurBudget.reset();
      _syncBlurMode();
      _ensureTicker(); // 让整层强度平滑归零
      _repaint.notify();
    }
  }

  void _ensureTicker() {
    if (_ticker.isActive) return;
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
    // 对齐 AMLL MAX_FRAME_DELTA：页面挂起后首帧 delta 过大，直接钳制，
    // 避免动画以秒级时长过冲。
    if (dt > 0.1) dt = 0.1;
    if (dt < 0.0005) return;

    var moving = false;

    if (_clock.isRunning) {
      _clock.tick(dt);
      _c.positionMs = _clock.valueMs;
      // 时钟推进换行 → 级联（对齐 AMLL PlaybackTick）。
      _maybeRetarget(stagger: true);
      moving = true;
    }

    // 只推进视口窗口内的弹簧：窗口外的行已「停驻」在目标，无需每帧求解。
    var springsMoved = false;
    if (_glide) {
      // 刚性滚动：所有行按同一条偏移弹簧平移，行距不会抖。
      if (!_glideSpring.arrived()) {
        _glideSpring.update(dt);
        _applyGlide(_glideSpring.current);
        springsMoved = true;
      }
      if (_glideExitPending && _glideSpring.arrived()) {
        _finishGlide();
        _repaint.notify();
      }
    } else {
      final we = math.min(_winEnd, _y.length);
      for (var i = _winStart; i < we; i++) {
        final s = _y[i];
        if (!s.arrived()) {
          _c.y[i] = s.update(dt);
          springsMoved = true;
        }
      }
    }
    if (springsMoved) moving = true;
    final visualsMoved = _animateVisuals(dt);
    if (visualsMoved) moving = true;

    if (!moving) _ticker.stop();
    // 非激活外观静止 = 烘焙可重建（与 ticker 保活正交：播放中时钟常开，
    // 但静态层早已停驻，见 D2a）。
    final wasIdle = _c.staticIdle;
    _c.staticIdle = !springsMoved && !visualsMoved;
    if (!moving) {
      // 收敛帧：动画刚停，补一次重绘，让 painter 在「静止 + 无过渡」状态
      // 下重建烘焙图（此后贴图帧不再有 ticker 驱动）。
      if (!wasIdle) _repaint.notify();
    }
    // 只有真正会改变画面时才重绘：整行级歌词（无逐字片段）且弹簧/过渡静止时，
    // 时钟推进并不改变任何像素，没必要按 60fps 重绘整墙。
    final sweeping =
        _clock.isRunning &&
        _c.active >= 0 &&
        _c.active < _c.groups.length &&
        _c.wordSweep &&
        _sweepActiveFor(_c.groups[_c.active]);
    if (moving || sweeping) _repaint.notify();
  }

  /// 该行是否有会随播放推进的扫亮（主行逐字，或显示中的翻译 / 音译扫亮）。
  /// 只有**真实字级时间轴**才扫亮；普通逐行歌词整行切换，不逐帧变。
  /// 逐字提前换行后、行正式开始前扫亮尚未起步，不据此拉起 60fps 重绘。
  bool _sweepActiveFor(LyricGroup g) =>
      _clock.valueMs >= g.original.timeMs &&
      (_Painter._hasRealWordTiming(g.fragments) ||
          (_c.showTranslation &&
              _Painter._hasRealWordTiming(g.translationFragments)) ||
          (_c.showRomanization &&
              _Painter._hasRealWordTiming(g.romajiFragments)));

  /// 平滑「点亮 / 熄灭 / 缩放 / 失焦」过渡态（只处理视口窗口内的行）。
  ///
  /// 用指数趋近而不是给每行再挂弹簧：行数可达数百，弹簧对象与逐帧求解
  /// 成本不划算，且这几项都是纯装饰量，指数平滑足够。
  bool _animateVisuals(double dt) {
    final n = _fade.length;
    if (n == 0) return false;
    final we = math.min(_winEnd, n);
    if (!widget.animate) {
      // 性能模式：直接吸附到目标，不做过渡。
      var changed = false;
      for (var i = _winStart; i < we; i++) {
        final ft = i == _c.active ? 1.0 : 0.0;
        final st = widget.enableScale ? 1.0 - (1.0 - ft) * 0.03 : 1.0;
        final bt = _blurTargetFor(i);
        if (_fade[i] != ft || _scale[i] != st || _blur[i] != bt) changed = true;
        _fade[i] = ft;
        _scale[i] = st;
        _blur[i] = bt;
      }
      final pt = _panelBlurTarget();
      if (_blurStrength != pt) changed = true;
      _blurStrength = pt;
      _c.blurStrengthSettled = true;
      // ⚠ 重绘走 _repaint.notify()（不触发 build），所以上下文必须在这里同步，
      // 不能只靠 build 里的 _syncStyle（否则整层档在两次位置事件之间强度恒为 0）。
      _syncBlurMode();
      return changed;
    }
    var moving = false;
    final pt = _panelBlurTarget();
    if ((_blurStrength - pt).abs() > 0.01) {
      var p = _blurStrength;
      p += (pt - p) * (1 - math.exp(-dt / kBlurTau));
      if ((pt - p).abs() < 0.01) p = pt;
      _blurStrength = p;
      moving = true;
    } else if (_blurStrength != pt) {
      _blurStrength = pt;
    }
    _c.blurStrengthSettled = _blurStrength == pt;
    for (var i = _winStart; i < we; i++) {
      final active = i == _c.active;
      final ft = active ? 1.0 : 0.0;
      var f = _fade[i];
      if (f != ft) {
        final tau = ft > f ? kActivateTauIn : kActivateTauOut;
        f += (ft - f) * (1 - math.exp(-dt / tau));
        if ((ft - f).abs() < 0.002) f = ft;
        _fade[i] = f;
        moving = true;
      }
      final st = widget.enableScale ? 1.0 - (1.0 - f) * 0.03 : 1.0;
      if ((_scale[i] - st).abs() > 1e-4) moving = true;
      _scale[i] = st;
      final bt = _blurTargetFor(i);
      var b = _blur[i];
      if ((b - bt).abs() > 0.01) {
        b += (bt - b) * (1 - math.exp(-dt / kBlurTau));
        if ((bt - b).abs() < 0.01) b = bt;
        _blur[i] = b;
        moving = true;
      } else if (b != bt) {
        _blur[i] = bt;
      }
    }
    // 同上：上下文里的整层强度/档位随动画一起同步。
    _syncBlurMode();
    return moving;
  }
}
