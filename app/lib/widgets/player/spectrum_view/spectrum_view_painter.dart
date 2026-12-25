// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../spectrum_view.dart';

class _SpectrumPainter extends CustomPainter {
  _SpectrumPainter({
    required this.barWidth,
    required this.radius,
    this.ringGeometry,
    super.repaint,
  });

  static const int fftSize = 128;
  // 频谱 v2 覆盖 40–16kHz，128 带全部参与绘制。旧实现的 `skipLow = 8`
  // 是 80–2000Hz 时代的遗留；需要旧观感的样式通过声明式 `display` 频带
  // 窗口（styles/legacy_spectrum_style.dart）显式声明，不再硬编码在画笔里。
  static const double attack = 0.4;
  static const double decay = 0.88;

  double barWidth;
  double radius;
  Color color = Colors.transparent;
  SpectrumStyleRenderer style = spectrumStyleRendererFor('bars');
  bool reverse = false;

  /// `ring` 样式围绕封面绘制时的轮廓几何。
  SpectrumRingGeometry? ringGeometry;

  /// 是否绘制峰值保持线（由偏好控制，默认关）。
  bool showPeak = false;
  int nowMs = 0;

  final List<Float64List> _prev = [Float64List(fftSize), Float64List(fftSize)];
  final List<Float64List> _curr = [Float64List(fftSize), Float64List(fftSize)];
  final List<Float64List> _display = [
    Float64List(fftSize),
    Float64List(fftSize),
  ];
  Float64List _stereo = Float64List(fftSize * 2);
  final Float64List _peakL = Float64List(fftSize);
  final Float64List _peakR = Float64List(fftSize);
  bool _hasPeak = false;

  /// 最近一帧事件声明的源频率范围（Hz）；供声明式显示窗口重采样。
  int _sourceMinHz = 40;
  int _sourceMaxHz = 16000;

  /// 声明式显示窗口的重采样器（仅 [SpectrumStyleRenderer.display] 非空的
  /// 样式使用；索引表按窗口/源范围缓存，逐帧零分配）。
  SpectrumBandResampler? _resampler;
  SpectrumBandView? _resamplerBand;
  int _resamplerMinHz = 40;
  int _resamplerMaxHz = 16000;
  Float64List _mappedL = Float64List(0);
  Float64List _mappedR = Float64List(0);
  Float64List _mappedPeakL = Float64List(0);
  Float64List _mappedPeakR = Float64List(0);

  /// 实测帧间隔（ms）：由 [FftFrame.intervalMs] 播种、按实际到达间隔平滑，
  /// 随引擎事件档位（50/300/1000ms）自适应。
  double _intervalMs = spectrumDefaultIntervalMs;
  int _lastUpdateMs = 0;
  int _lastPaintMs = 0;

  void pushFrame(FftFrame frame, int nowMs) {
    final l = frame.ldata;
    final r = frame.rdata;
    for (var i = 0; i < fftSize; i++) {
      _prev[0][i] = _curr[0][i];
      _prev[1][i] = _curr[1][i];
      _curr[0][i] = i < l.length ? _finite(l[i]) : 0.0;
      _curr[1][i] = i < r.length ? _finite(r[i]) : 0.0;
      _peakL[i] = i < frame.lpeak.length ? _finite(frame.lpeak[i]) : 0.0;
      _peakR[i] = i < frame.rpeak.length ? _finite(frame.rpeak[i]) : 0.0;
    }
    _hasPeak = frame.lpeak.isNotEmpty || frame.rpeak.isNotEmpty;
    if (frame.minHz > 0 && frame.maxHz > frame.minHz) {
      _sourceMinHz = frame.minHz;
      _sourceMaxHz = frame.maxHz;
    }
    final measured = _lastUpdateMs > 0 ? nowMs - _lastUpdateMs : 0;
    _intervalMs = updateSpectrumInterval(
      _intervalMs,
      measured,
      configuredMs: frame.intervalMs.toDouble(),
    );
    _lastUpdateMs = nowMs;
  }

  static double _finite(double v) => v.isFinite && v >= 0 ? v : 0.0;

  void reset() {
    for (final b in _prev) {
      b.fillRange(0, fftSize, 0);
    }
    for (final b in _curr) {
      b.fillRange(0, fftSize, 0);
    }
    for (final b in _display) {
      b.fillRange(0, fftSize, 0);
    }
    _stereo.fillRange(0, _stereo.length, 0);
    _peakL.fillRange(0, fftSize, 0);
    _peakR.fillRange(0, fftSize, 0);
    _hasPeak = false;
    _lastUpdateMs = nowMs;
    _lastPaintMs = nowMs;
    _intervalMs = spectrumDefaultIntervalMs;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final t = spectrumInterpolationProgress(nowMs, _lastUpdateMs, _intervalMs);
    final dtMs = _lastPaintMs > 0
        ? (nowMs - _lastPaintMs).toDouble()
        : spectrumFrameMs;
    _lastPaintMs = nowMs;
    final attackK = spectrumAttackFactor(dtMs, attack: attack);
    final decayK = spectrumDecayFactor(dtMs, decay: decay);
    for (var c = 0; c < 2; c++) {
      final prev = _prev[c];
      final curr = _curr[c];
      final disp = _display[c];
      for (var i = 0; i < fftSize; i++) {
        final target = _finite(prev[i] + (curr[i] - prev[i]) * t);
        if (target > disp[i]) {
          disp[i] += (target - disp[i]) * attackK;
        } else {
          disp[i] = disp[i] * decayK + target * (1 - decayK);
        }
      }
    }

    final display = style.display;
    final int usableLen;
    final int channelLength;
    final Float64List viewPeakL;
    final Float64List viewPeakR;
    if (display == null) {
      usableLen = _buildBins();
      channelLength = fftSize;
      viewPeakL = _peakL;
      viewPeakR = _peakR;
    } else {
      final resampler = _ensureResampler(display.band);
      resampler.resample(_display[0], _mappedL, display.response);
      resampler.resample(_display[1], _mappedR, display.response);
      resampler.resample(_peakL, _mappedPeakL, display.response);
      resampler.resample(_peakR, _mappedPeakR, display.response);
      channelLength = resampler.visibleBins;
      usableLen = _buildMappedBins(channelLength);
      viewPeakL = _mappedPeakL;
      viewPeakR = _mappedPeakR;
    }
    if (usableLen <= 0) return;

    style.paint(
      canvas,
      size,
      SpectrumPaintContext(
        stereo: _stereo,
        usableLen: usableLen,
        barWidth: barWidth,
        radius: radius,
        color: color,
        ring: ringGeometry,
      ),
    );
    _drawPeakLine(canvas, size, viewPeakL, viewPeakR, channelLength);
  }

  /// 峰值保持线：引擎算好；声明式样式按其显示窗口重映射后描线（不做 DSP）。
  void _drawPeakLine(
    Canvas canvas,
    Size size,
    Float64List peakL,
    Float64List peakR,
    int channelLength,
  ) {
    if (!showPeak || !_hasPeak || !style.drawsPeakLine) return;
    final total = channelLength * 2;
    if (total <= 1) return;
    final path = Path();
    for (var i = 0; i < total; i++) {
      final isLeft = i < channelLength;
      final src = isLeft
          ? (reverse ? (channelLength - 1 - i) : i)
          : i - channelLength;
      final v = isLeft ? peakL[channelLength - 1 - src] : peakR[src];
      final x = size.width * i / (total - 1);
      final y = size.height - v.clamp(0.0, 1.0) * size.height;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color.withValues(alpha: 0.85)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  SpectrumBandResampler _ensureResampler(SpectrumBandView band) {
    final cached = _resampler;
    final oldBand = _resamplerBand;
    if (cached != null &&
        oldBand != null &&
        oldBand.minHz == band.minHz &&
        oldBand.maxHz == band.maxHz &&
        oldBand.binsPerChannel == band.binsPerChannel &&
        oldBand.skipLowBins == band.skipLowBins &&
        _resamplerMinHz == _sourceMinHz &&
        _resamplerMaxHz == _sourceMaxHz) {
      return cached;
    }
    final resampler = SpectrumBandResampler(
      sourceBins: fftSize,
      sourceMinHz: _sourceMinHz.toDouble(),
      sourceMaxHz: _sourceMaxHz.toDouble(),
      band: band,
    );
    _resampler = resampler;
    _resamplerBand = band;
    _resamplerMinHz = _sourceMinHz;
    _resamplerMaxHz = _sourceMaxHz;
    final n = resampler.visibleBins;
    _mappedL = Float64List(n);
    _mappedR = Float64List(n);
    _mappedPeakL = Float64List(n);
    _mappedPeakR = Float64List(n);
    return resampler;
  }

  int _buildBins() {
    final channelLength = fftSize;
    for (var i = 0; i < channelLength; i++) {
      final src = reverse ? (channelLength - 1 - i) : i;
      _stereo[i] = _display[0][fftSize - 1 - src];
      _stereo[channelLength + i] = _display[1][src];
    }
    return channelLength * 2;
  }

  /// 把声明式重映射后的每声道频带拼成镜像双声道（左倒序 + 右正序）。
  int _buildMappedBins(int channelLength) {
    if (channelLength <= 0) return 0;
    final needed = channelLength * 2;
    if (_stereo.length < needed) _stereo = Float64List(needed);
    for (var i = 0; i < channelLength; i++) {
      final src = reverse ? (channelLength - 1 - i) : i;
      _stereo[i] = _mappedL[channelLength - 1 - src];
      _stereo[channelLength + i] = _mappedR[src];
    }
    return needed;
  }

  @override
  bool shouldRepaint(covariant _SpectrumPainter old) =>
      old.nowMs != nowMs ||
      old.barWidth != barWidth ||
      old.radius != radius ||
      old.color != color ||
      old.style.id != style.id ||
      old.reverse != reverse ||
      old.showPeak != showPeak ||
      old.ringGeometry != ringGeometry;
}
