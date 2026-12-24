// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 全屏播放器「流沙」背景（对齐上游 AMLL `TitaniumRenderer`）。
///
/// 上游实现：https://github.com/amll-dev/applemusic-like-lyrics
/// `@applemusic-like-lyrics/core` 0.7.2 `src/bg-render/titanium/index.ts`
/// （AGPL-3.0-only）。
///
/// 画面全部由片元着色器 `shaders/titanium.frag` 程序化生成：封面只用于一次性
/// 提取 4 色 OkLab 调色板（[createTitaniumPalette]），每帧零纹理采样。Dart 侧
/// 只负责推进颜色呼吸/调色板过渡/锋线迁移/粒子流时间/低频脉冲等时间状态，
/// 并在暂停冻结且过渡完成后停表。
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../services/playback/playback_notifier.dart';
import '../../../services/render/gpu_readback.dart';
import '../../list/cover_image.dart';
import 'fluid_background.dart' show fluidBassPulse, fluidRenderSize;
import 'paint_utils.dart';
import 'titanium_palette.dart';
import 'titanium_shader.dart';

/// 封面取色解码尺寸（与流体一致，最长边 64px）。
const int kTitaniumCoverDecodePx = 64;

/// 调色板过渡时长（毫秒，对齐上游 `PALETTE_TRANSITION_MS`）。
const int kTitaniumPaletteTransitionMs = 1400;

/// 颜色与光照完成一轮循环所需的流动时间（秒，对齐 `COLOR_CYCLE_SECONDS`）。
const double kTitaniumColorCycleSeconds = 8.0;

/// 粒子沿锋线切线走完一轮所需的流动时间（秒，对齐 `FLOW_CYCLE_SECONDS`）。
const double kTitaniumFlowCycleSeconds = 4.0;

/// 粒子每轮沿切线前进的距离（屏幕 UV，对齐 `FLOW_LENGTH`）。
const double kTitaniumFlowLength = 0.04;

/// 锋线纵向偏移随机范围（对齐 `CREST_SHIFT_Y`）。
const double kTitaniumCrestShiftY = 0.12;

/// 低频最强时粒子流速额外增加的比例（对齐 `LOW_FREQ_FLOW_GAIN`）。
const double kTitaniumLowFreqFlowGain = 0.35;

/// 锋线迁移默认时长（毫秒，对齐 `DEFAULT_CREST_SHIFT_MS`）。
const int kTitaniumDefaultCrestShiftMs = 2000;

/// 低频脉冲平滑系数（与流体共用上游 `BASS_ATTACK` / `BASS_DECAY`）。
const double _bassAttack = 0.45;
const double _bassDecay = 0.14;

const double _tau = math.pi * 2;

double _clamp01(double v) => v.clamp(0.0, 1.0).toDouble();

double _lerp(double from, double to, double amount) =>
    from + (to - from) * amount;

/// 全屏播放器流沙背景。
class TitaniumBackground extends ConsumerStatefulWidget {
  const TitaniumBackground({
    super.key,
    this.cover,
    this.playing = true,
    this.animate = true,
    this.flowSpeed = 4,
    this.renderScale = 0.5,
    this.fps = 30,
    this.freezeOnPause = false,
    this.beat = false,
    this.hasLyric = false,
    this.grain = 0.7,
    this.sparkle = 0.75,
    this.sheen = 0.5,
    this.metalness = 0.35,
    this.crestShiftMs = kTitaniumDefaultCrestShiftMs,
    this.dithering = true,
    this.paletteAlgorithm = kPaletteAlgorithmAuto,
    this.onReady,
  });

  final String? cover;
  final bool playing;

  /// 是否运行动画（性能模式下置 false，只呈现静态帧）。
  final bool animate;
  final double flowSpeed;
  final double renderScale;
  final int fps;
  final bool freezeOnPause;
  final bool beat;

  /// 是否有歌词（有歌词时背景收敛，减少对歌词可读性的干扰）。
  final bool hasLyric;

  final double grain;
  final double sparkle;
  final double sheen;
  final double metalness;
  final int crestShiftMs;
  final bool dithering;
  final String paletteAlgorithm;

  /// 首个可绘制状态就绪时回调一次（供预览层淡出）。
  final VoidCallback? onReady;

  @override
  ConsumerState<TitaniumBackground> createState() => _TitaniumBackgroundState();
}

class _TitaniumBackgroundState extends ConsumerState<TitaniumBackground>
    with SingleTickerProviderStateMixin {
  final _Repaint _repaint = _Repaint();
  late final Ticker _ticker;

  ui.FragmentShader? _shader;
  ui.Image? _smallImage;

  int _version = 0;
  ImageStream? _stream;
  ImageStreamListener? _listener;

  /// 当前封面直方图；切换取色算法时无需重新解码封面。
  List<ColorCount>? _histogram;

  int _lastTickUs = 0;
  int _lastFrameUs = 0;
  double _frameTimeMs = 0;
  double _flowTimeMs = 0;
  double _smoothedVolume = 0;
  double _targetVolume = 0;
  double _smoothedPulse = 0;
  FftFrame? _lastFft;

  /// 调色板过渡已过的毫秒数（与渲染时钟共用时间）。
  double _paletteTransitionElapsed = kTitaniumPaletteTransitionMs.toDouble();
  final List<double> _fromColors = titaniumDefaultOkLab();
  final List<double> _toColors = titaniumDefaultOkLab();
  final List<double> _colorBuffer = titaniumDefaultOkLab();

  /// 每个实例固定的随机偏移（seed + 颗粒偏移）。
  late final List<double> _seed = List.generate(3, (_) => _rng.nextDouble() * _tau);
  late final List<double> _grainOffset = [
    _rng.nextDouble(),
    _rng.nextDouble(),
  ];
  final math.Random _rng = math.Random();
  final List<int> _paletteOrder = [0, 1, 2, 3];

  /// 锋线姿态：xy 为两个谐波相位偏移，z 为纵向偏移。
  final List<double> _crestMotion = [0, 0, 0];
  final List<double> _crestFrom = [0, 0, 0];
  final List<double> _crestTo = [0, 0, 0];
  double _crestShiftElapsed = 0;

  double _lyricScrim = 0;
  double _lyricScrimTarget = 0;

  double _devicePixelRatio = 1.0;
  bool _reportedReady = false;

  @override
  void initState() {
    super.initState();
    _rollPaletteOrder();
    _lyricScrimTarget = widget.hasLyric ? 1 : 0;
    _lyricScrim = _lyricScrimTarget;
    _ticker = createTicker(_tick);
    _resolveCover();
    if (widget.animate) {
      _ensureTicker();
    } else {
      _crestShiftElapsed = widget.crestShiftMs.toDouble();
    }
    if (kEnableTitaniumShader) {
      _loadShader();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _reportReady();
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _devicePixelRatio =
        MediaQuery.maybeDevicePixelRatioOf(context) ?? _devicePixelRatio;
  }

  @override
  void didUpdateWidget(TitaniumBackground old) {
    super.didUpdateWidget(old);
    if (old.cover != widget.cover) _resolveCover();
    if (old.hasLyric != widget.hasLyric) {
      _lyricScrimTarget = widget.hasLyric ? 1 : 0;
      _ensureTicker();
    }
    if (old.animate != widget.animate) {
      if (widget.animate) {
        _ensureTicker();
      } else {
        if (_ticker.isActive) _ticker.stop();
        _settleStatic();
      }
    } else if (old.playing != widget.playing ||
        old.freezeOnPause != widget.freezeOnPause) {
      if (_isFlowing) _ensureTicker();
    }
    if (old.beat && !widget.beat) {
      _smoothedPulse = 0;
      _lastFft = null;
      _targetVolume = 0;
    }
    if (old.paletteAlgorithm != widget.paletteAlgorithm) {
      final entries = _histogram;
      if (entries != null) _applyPalette(entries, immediate: true);
    }
    if (old.fps != widget.fps) {
      // 帧间隔在 _tick 中按 widget.fps 动态计算，无需重建 ticker。
      _ensureTicker();
    }
    _repaint.notify();
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener!);
    _ticker.dispose();
    _repaint.dispose();
    _shader?.dispose();
    _smallImage?.dispose();
    super.dispose();
  }

  bool get _isFlowing => widget.playing || !widget.freezeOnPause;

  double get _renderScale => widget.renderScale.clamp(0.25, 2.0).toDouble();

  void _ensureTicker() {
    if (!widget.animate || _ticker.isActive) return;
    _lastTickUs = 0;
    _lastFrameUs = 0;
    _ticker.start();
  }

  void _reportReady() {
    if (_reportedReady || widget.onReady == null) return;
    _reportedReady = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onReady?.call();
    });
  }

  /// 静态模式（性能模式停表）：立即完成调色板/锋线/歌词收敛过渡。
  void _settleStatic() {
    _paletteTransitionElapsed = kTitaniumPaletteTransitionMs.toDouble();
    _updateColorBuffer();
    _crestShiftElapsed = math.max(0, widget.crestShiftMs).toDouble();
    _updateCrestMotion();
    _lyricScrim = _lyricScrimTarget;
    _repaint.notify();
  }

  Future<void> _loadShader() async {
    final program = await TitaniumShaderLoader.load();
    if (!mounted) return;
    if (program == null) {
      // 着色器不可用：保留主题渐变兜底，并让预览层淡出。
      _reportReady();
      return;
    }
    setState(() => _shader = program.fragmentShader());
    // 着色器首帧绘制后上报就绪；封面调色板会在其后 1400ms 内平滑过渡。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _reportReady();
    });
    _ensureTicker();
  }

  // ── 封面取色 ─────────────────────────────────────────────────────────

  ImageProvider? _providerFor(String? cover) {
    return coverImageProvider(cover, decodeWidth: kTitaniumCoverDecodePx);
  }

  void _resolveCover() {
    final version = ++_version;
    _stream?.removeListener(_listener!);
    _stream = null;
    _listener = null;
    final cover = widget.cover;
    if (cover == null || cover.isEmpty) {
      _histogram = null;
      _transitionToColors(titaniumDefaultOkLab(), immediate: !widget.animate);
      _repaint.notify();
      return;
    }
    final provider = _providerFor(cover);
    if (provider == null) return;
    final listener = ImageStreamListener(
      (info, _) => unawaited(_handleCoverImage(info.image, version)),
      onError: (_, _) {},
    );
    _listener = listener;
    _stream = provider.resolve(ImageConfiguration.empty)..addListener(listener);
  }

  Future<void> _handleCoverImage(ui.Image img, int version) async {
    // flutter test 的 fake-async / 软件光栅化无法保证 toByteData；
    // 测试只验证构建不崩。
    if (Platform.environment.containsKey('FLUTTER_TEST')) return;
    ByteData? bytes;
    try {
      bytes = await img.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
    } catch (_) {
      bytes = null;
    }
    if (bytes == null || !mounted || version != _version) return;
    final raw = bytes.buffer.asUint8List(
      bytes.offsetInBytes,
      bytes.lengthInBytes,
    );
    // 独显（AMD）上 toByteData 可能全 0（flutter#196265）：保留默认配色，
    // 避免整块背景被渲染成纯黑。
    if (isBlankReadback(raw)) return;
    final entries = buildColorHistogramFromRgba(raw, img.width, img.height);
    if (entries.isEmpty) return;
    _histogram = entries;
    _rollCrestTarget();
    _applyPalette(entries, immediate: !widget.animate);
  }

  void _rollPaletteOrder() {
    for (var i = 0; i < _paletteOrder.length; i++) {
      _paletteOrder[i] = i;
    }
    for (var i = _paletteOrder.length - 1; i > 0; i--) {
      final swapIndex = _rng.nextInt(i + 1);
      final tmp = _paletteOrder[i];
      _paletteOrder[i] = _paletteOrder[swapIndex];
      _paletteOrder[swapIndex] = tmp;
    }
  }

  void _applyPalette(List<ColorCount> entries, {required bool immediate}) {
    _rollPaletteOrder();
    final result = createTitaniumPalette(entries, widget.paletteAlgorithm);
    final next = titaniumPaletteToOkLab(result.palette, _paletteOrder);
    _transitionToColors(next, immediate: immediate);
    _repaint.notify();
  }

  void _transitionToColors(List<double> next, {required bool immediate}) {
    if (immediate) {
      _fromColors.setAll(0, next);
    } else {
      _updateColorBuffer();
      _fromColors.setAll(0, _colorBuffer);
    }
    _toColors.setAll(0, next);
    _paletteTransitionElapsed = immediate
        ? kTitaniumPaletteTransitionMs.toDouble()
        : 0;
    _updateColorBuffer();
  }

  void _updateColorBuffer() {
    if (_paletteTransitionElapsed >= kTitaniumPaletteTransitionMs) {
      _colorBuffer.setAll(0, _toColors);
      return;
    }
    final progress =
        (_paletteTransitionElapsed / kTitaniumPaletteTransitionMs).clamp(0.0, 1.0);
    final eased = 0.5 - 0.5 * math.cos(math.pi * progress);
    for (var i = 0; i < _colorBuffer.length; i++) {
      _colorBuffer[i] = _lerp(_fromColors[i], _toColors[i], eased);
    }
  }

  // ── 锋线姿态 ─────────────────────────────────────────────────────────

  void _rollCrestTarget() {
    _updateCrestMotion();
    _crestFrom.setAll(0, _crestMotion);
    for (var i = 0; i < 2; i++) {
      final sweep = (0.25 + _rng.nextDouble() * 0.6) * _tau;
      _crestTo[i] = _crestMotion[i] +
          (_rng.nextBool() ? -sweep : sweep);
    }
    _crestTo[2] = (_rng.nextDouble() - 0.5) * 2 * kTitaniumCrestShiftY;
    _crestShiftElapsed = widget.animate ? 0 : widget.crestShiftMs.toDouble();
    if (!widget.animate) _updateCrestMotion();
  }

  void _updateCrestMotion() {
    final duration = math.max(0, widget.crestShiftMs).toDouble();
    if (duration <= 0 || _crestShiftElapsed >= duration) {
      _crestMotion.setAll(0, _crestTo);
      for (var i = 0; i < 2; i++) {
        _crestMotion[i] = ((_crestMotion[i] % _tau) + _tau) % _tau;
      }
      _crestTo.setAll(0, _crestMotion);
      return;
    }
    final t = _crestShiftElapsed / duration;
    final eased = t * t * t * (t * (t * 6 - 15) + 10);
    for (var i = 0; i < _crestMotion.length; i++) {
      _crestMotion[i] = _lerp(_crestFrom[i], _crestTo[i], eased);
    }
  }

  // ── 帧循环 ───────────────────────────────────────────────────────────

  void _tick(Duration elapsed) {
    final us = elapsed.inMicroseconds;
    if (_lastTickUs == 0) {
      _lastTickUs = us;
      _lastFrameUs = us;
      return;
    }
    final intervalUs = (1000000 / widget.fps.clamp(1, 240)).round();
    final delta = us - _lastTickUs;
    if (delta < intervalUs) return;
    final frameDeltaMs = math.min(250.0, (us - _lastFrameUs) / 1000.0);
    if (frameDeltaMs <= 0) return;
    _lastFrameUs = us;
    _lastTickUs = us - (delta % intervalUs);

    final flowing = _isFlowing;
    if (flowing && widget.flowSpeed > 0) {
      _frameTimeMs += frameDeltaMs * widget.flowSpeed;
      _flowTimeMs += frameDeltaMs *
          widget.flowSpeed *
          (1 + kTitaniumLowFreqFlowGain * _smoothedVolume);
    }

    final volumeStep = math.min(1.0, frameDeltaMs / 120.0);
    _smoothedVolume += (_targetVolume - _smoothedVolume) * volumeStep;
    _updateVolume();

    if (_paletteTransitionElapsed < kTitaniumPaletteTransitionMs) {
      _paletteTransitionElapsed = math.min(
        kTitaniumPaletteTransitionMs.toDouble(),
        _paletteTransitionElapsed + frameDeltaMs,
      );
      _updateColorBuffer();
    }
    if (_crestShiftElapsed < widget.crestShiftMs) {
      _crestShiftElapsed = math.min(
        widget.crestShiftMs.toDouble(),
        _crestShiftElapsed + frameDeltaMs,
      );
    }
    _updateCrestMotion();
    final scrimStep = math.min(1.0, frameDeltaMs / 350.0);
    _lyricScrim += (_lyricScrimTarget - _lyricScrim) * scrimStep;

    _repaint.notify();

    // 冻结且过渡已收敛：停表（静态帧），播放恢复时由 didUpdateWidget 重启。
    if (!flowing &&
        _paletteTransitionElapsed >= kTitaniumPaletteTransitionMs &&
        _crestShiftElapsed >= widget.crestShiftMs &&
        (_lyricScrimTarget - _lyricScrim).abs() < 0.001) {
      if (_ticker.isActive) _ticker.stop();
      _lastTickUs = 0;
      _lastFrameUs = 0;
    }
  }

  /// 更新低频脉冲目标音量（0~1）。未开节拍恒为 0（中性，不调制）。
  void _updateVolume() {
    if (!widget.beat) {
      if (_targetVolume != 0) {
        _targetVolume = 0;
        _smoothedPulse = 0;
        _lastFft = null;
      }
      return;
    }
    if (!widget.playing) return;
    final fft = ref.read(playbackProvider).fft;
    if (fft == null || identical(fft, _lastFft)) return;
    _lastFft = fft;
    final pulse = fluidBassPulse(fft.ldata, fft.rdata);
    final factor = pulse > _smoothedPulse ? _bassAttack : _bassDecay;
    _smoothedPulse += factor * (pulse - _smoothedPulse);
    _targetVolume = _clamp01(_smoothedPulse);
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: CustomPaint(
        painter: _TitaniumPainter(this, _repaint, _shader),
        size: Size.infinite,
      ),
    );
  }
}

class _Repaint extends ChangeNotifier {
  void notify() => notifyListeners();
}

class _TitaniumPainter extends CustomPainter {
  _TitaniumPainter(this.s, Listenable repaint, this.shader)
    : super(repaint: repaint);

  final _TitaniumBackgroundState s;
  final ui.FragmentShader? shader;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    if (w <= 0 || h <= 0) return;
    final scale = s._renderScale;
    if ((scale < 0.999 || scale > 1.001) &&
        paintScaledOffscreen(
          canvas: canvas,
          size: size,
          smallPixels: fluidRenderSize(w, h, s._devicePixelRatio, scale),
          paintContent: _paintContent,
          previousImage: () => s._smallImage,
          adoptImage: (img) => s._smallImage = img,
          disposePrevious: (img) => WidgetsBinding.instance
              .addPostFrameCallback((_) => img.dispose()),
        )) {
      return;
    }
    _paintContent(canvas, size);
  }

  void _paintContent(Canvas canvas, Size size) {
    final shader = this.shader;
    // 着色器不可用：不绘制，露出下层主题渐变兜底。
    if (shader == null) return;
    final w = size.width;
    final h = size.height;
    if (w <= 0 || h <= 0) return;

    final widget = s.widget;
    final colorTime =
        (s._frameTimeMs / 1000 / kTitaniumColorCycleSeconds) % 1.0;
    shader
      ..setFloat(TitaniumUniforms.size, w)
      ..setFloat(TitaniumUniforms.size + 1, h)
      ..setFloat(TitaniumUniforms.aspect, w / h)
      ..setFloat(TitaniumUniforms.colorTime, colorTime)
      ..setFloat(TitaniumUniforms.flowTime, s._flowTimeMs / 1000)
      ..setFloat(
        TitaniumUniforms.flowSpeed,
        kTitaniumFlowLength / kTitaniumFlowCycleSeconds,
      );
    for (var i = 0; i < 12; i++) {
      shader.setFloat(TitaniumUniforms.color0 + i, s._colorBuffer[i]);
    }
    for (var i = 0; i < 3; i++) {
      shader.setFloat(TitaniumUniforms.seed + i, s._seed[i]);
      shader.setFloat(TitaniumUniforms.crestMotion + i, s._crestMotion[i]);
    }
    shader
      ..setFloat(TitaniumUniforms.grainOffset, s._grainOffset[0])
      ..setFloat(TitaniumUniforms.grainOffset + 1, s._grainOffset[1])
      ..setFloat(TitaniumUniforms.metal, widget.grain.clamp(0.0, 1.0))
      ..setFloat(TitaniumUniforms.metal + 1, widget.sparkle.clamp(0.0, 1.0))
      ..setFloat(TitaniumUniforms.metal + 2, widget.sheen.clamp(0.0, 1.0))
      ..setFloat(TitaniumUniforms.metal + 3, widget.metalness.clamp(0.0, 1.0))
      ..setFloat(TitaniumUniforms.lyricScrim, s._lyricScrim)
      ..setFloat(TitaniumUniforms.lowFreq, s._smoothedVolume)
      ..setFloat(
        TitaniumUniforms.enableDithering,
        widget.dithering ? 1.0 : 0.0,
      );

    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(_TitaniumPainter oldDelegate) => false;
}
