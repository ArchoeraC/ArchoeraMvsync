// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 播放页「流体」背景的调色板类渲染器共享实现。
///
/// Twist 涡旋 / Aurora 极光带 / Metaball 液态球 / Marbling 墨流都遵循同一套
/// 流程：封面 → 4 色 OkLab 调色板 → 过渡 → 单 pass 片元混色。本文件只保留
/// 「取色、过渡、计时、离屏缩放、回退」这些与具体算法无关的编排，渲染差异
/// 全部落在 `shaders/fluid_*.frag`。
///
/// 着色器不可用 / 测试环境 / 环境变量关闭时不着色，直接露出下层主题渐变
/// （与 `IsolationBackground` 一致，不崩不空）。
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart' show Ticker;

import '../../../services/render/gpu_readback.dart';
import '../../list/cover_image.dart';
import 'fluid_background.dart' show fluidRenderSize;
import 'paint_utils.dart';
import 'palette_fluid_shader.dart';
import 'titanium_palette.dart';

/// 调色板过渡时长（毫秒，对齐 Isolation / Titanium 的 1000ms）。
const int kPaletteFluidTransitionMs = 1000;

/// 四色 OkLab 混色流体背景（Twist / Aurora / Metaball / Marbling）。
class PaletteFluidBackground extends StatefulWidget {
  const PaletteFluidBackground({
    super.key,
    required this.renderer,
    this.cover,
    this.playing = true,
    this.animate = true,
    this.flowSpeed = 4,
    this.renderScale = 0.5,
    this.fps = 30,
    this.freezeOnPause = false,
    this.paletteAlgorithm = kPaletteAlgorithmAuto,
    this.onReady,
  });

  /// 渲染器 id（须在 [kPaletteFluidRendererIds] 内）。
  final String renderer;

  final String? cover;
  final bool playing;
  final bool animate;
  final double flowSpeed;
  final double renderScale;
  final int fps;
  final bool freezeOnPause;
  final String paletteAlgorithm;
  final VoidCallback? onReady;

  @override
  State<PaletteFluidBackground> createState() => _PaletteFluidBackgroundState();
}

class _PaletteFluidBackgroundState extends State<PaletteFluidBackground>
    with SingleTickerProviderStateMixin {
  final _Repaint _repaint = _Repaint();
  late final Ticker _ticker;
  ui.FragmentShader? _shader;
  ui.Image? _smallImage;

  int _version = 0;
  ImageStream? _stream;
  ImageStreamListener? _listener;
  List<ColorCount>? _histogram;

  int _lastTickUs = 0;
  int _lastFrameUs = 0;
  double _frameTimeMs = 0;
  double _devicePixelRatio = 1.0;
  bool _reportedReady = false;

  final math.Random _rng = math.Random();
  late final List<double> _randomValues = List.generate(
    3,
    (_) => _rng.nextDouble() * math.pi * 2,
  );
  final List<double> _flowParams = [0, 0, 0, 0];
  final List<int> _paletteOrder = [0, 1, 2, 3];

  late final List<double> _defaultOkLab = [
    for (final c in kTitaniumDefaultColors) ...srgbToOkLab(c),
  ];
  late final List<double> _fromColors = [..._defaultOkLab];
  late final List<double> _toColors = [..._defaultOkLab];
  late final List<double> _colorBuffer = [..._defaultOkLab];
  double _paletteElapsed = kPaletteFluidTransitionMs.toDouble();

  @override
  void initState() {
    super.initState();
    _rollRandomParameters();
    _rollPaletteOrder();
    _ticker = createTicker(_tick);
    _resolveCover();
    if (widget.animate) _ensureTicker();
    if (kEnablePaletteFluidShader) {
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
  void didUpdateWidget(PaletteFluidBackground old) {
    super.didUpdateWidget(old);
    if (old.renderer != widget.renderer) {
      _shader?.dispose();
      _shader = null;
      _loadShader();
    }
    if (old.cover != widget.cover) _resolveCover();
    if (old.animate != widget.animate) {
      if (widget.animate) {
        _ensureTicker();
      } else {
        if (_ticker.isActive) _ticker.stop();
        _paletteElapsed = kPaletteFluidTransitionMs.toDouble();
        _updateColorBuffer();
        _repaint.notify();
      }
    } else if (old.playing != widget.playing ||
        old.freezeOnPause != widget.freezeOnPause) {
      if (_isFlowing) _ensureTicker();
    }
    if (old.paletteAlgorithm != widget.paletteAlgorithm) {
      final entries = _histogram;
      if (entries != null) _applyPalette(entries, immediate: true);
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

  Future<void> _loadShader() async {
    final renderer = widget.renderer;
    final program = await PaletteFluidShaderLoader.load(renderer);
    if (!mounted || widget.renderer != renderer) return;
    if (program == null) {
      _reportReady();
      return;
    }
    setState(() => _shader = program.fragmentShader());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _reportReady();
    });
    _ensureTicker();
  }

  /// 每种渲染器有自己的参数语义，但都塞进同一个 `uFlowParams`（见各 shader 头注释）。
  void _rollRandomParameters() {
    for (var i = 0; i < _randomValues.length; i++) {
      _randomValues[i] = _rng.nextDouble() * math.pi * 2;
    }
    switch (widget.renderer) {
      case 'aurora':
        _flowParams[0] = 2.2 + _rng.nextDouble() * 1.1; // 条带频率
        _flowParams[1] = 0.9 + _rng.nextDouble() * 0.7; // 噪声振幅
        _flowParams[2] = 0.8 + _rng.nextDouble() * 0.8; // 锐度
        _flowParams[3] = _rng.nextDouble() * math.pi * 2; // 相位
      case 'metaball':
        _flowParams[0] = 0.85 + _rng.nextDouble() * 0.3; // 球半径
        _flowParams[1] = 0.6 + _rng.nextDouble() * 0.6; // 漂移速度
        _flowParams[2] = 1.6 + _rng.nextDouble() * 0.8; // 权重指数
        _flowParams[3] = 0.5 + _rng.nextDouble() * 0.5; // 边缘光强度
      case 'marbling':
        _flowParams[0] = 0.7 + _rng.nextDouble() * 0.4; // warp 幅度
        _flowParams[1] = 1.8 + _rng.nextDouble() * 1.0; // 频率
        _flowParams[2] = 0.8 + _rng.nextDouble() * 0.4; // 墨脉强度
        _flowParams[3] = _rng.nextDouble() * math.pi * 2; // 相位
      default: // twist
        _flowParams[0] = 0.55 + _rng.nextDouble() * 0.5; // 涡旋半径
        _flowParams[1] =
            (0.7 + _rng.nextDouble() * 0.7) *
            (_rng.nextBool() ? 1 : -1); // 涡旋角度（带方向）
        _flowParams[2] = 0.8 + _rng.nextDouble() * 0.5; // 径向色带尺度
        _flowParams[3] = _rng.nextDouble() * math.pi * 2; // 相位
    }
  }

  void _rollPaletteOrder() {
    for (var i = 0; i < _paletteOrder.length; i++) {
      _paletteOrder[i] = i;
    }
    for (var i = _paletteOrder.length - 1; i > 0; i--) {
      final j = _rng.nextInt(i + 1);
      final tmp = _paletteOrder[i];
      _paletteOrder[i] = _paletteOrder[j];
      _paletteOrder[j] = tmp;
    }
  }

  void _resolveCover() {
    final version = ++_version;
    _stream?.removeListener(_listener!);
    _stream = null;
    _listener = null;
    final cover = widget.cover;
    if (cover == null || cover.isEmpty) {
      _histogram = null;
      _transitionToColors(_defaultOkLab, immediate: !widget.animate);
      _repaint.notify();
      return;
    }
    final provider = coverImageProvider(cover, decodeWidth: 64);
    if (provider == null) return;
    final listener = ImageStreamListener(
      (info, _) => unawaited(_handleCoverImage(info.image, version)),
      onError: (_, _) {},
    );
    _listener = listener;
    _stream = provider.resolve(ImageConfiguration.empty)..addListener(listener);
  }

  Future<void> _handleCoverImage(ui.Image img, int version) async {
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
    if (isBlankReadback(raw)) return;
    final entries = buildColorHistogramFromRgba(raw, img.width, img.height);
    if (entries.isEmpty) return;
    _histogram = entries;
    _rollRandomParameters();
    _applyPalette(entries, immediate: !widget.animate);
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
    _paletteElapsed = immediate ? kPaletteFluidTransitionMs.toDouble() : 0;
    _updateColorBuffer();
  }

  void _updateColorBuffer() {
    if (_paletteElapsed >= kPaletteFluidTransitionMs) {
      _colorBuffer.setAll(0, _toColors);
      return;
    }
    final p = (_paletteElapsed / kPaletteFluidTransitionMs).clamp(0.0, 1.0);
    final eased = 0.5 - 0.5 * math.cos(math.pi * p);
    for (var i = 0; i < _colorBuffer.length; i++) {
      _colorBuffer[i] =
          _fromColors[i] + (_toColors[i] - _fromColors[i]) * eased;
    }
  }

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
    }
    if (_paletteElapsed < kPaletteFluidTransitionMs) {
      _paletteElapsed = math.min(
        kPaletteFluidTransitionMs.toDouble(),
        _paletteElapsed + frameDeltaMs,
      );
      _updateColorBuffer();
    }
    _repaint.notify();

    if (!flowing && _paletteElapsed >= kPaletteFluidTransitionMs) {
      if (_ticker.isActive) _ticker.stop();
      _lastTickUs = 0;
      _lastFrameUs = 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: CustomPaint(
        painter: _PaletteFluidPainter(this, _repaint, _shader),
        size: Size.infinite,
      ),
    );
  }
}

class _Repaint extends ChangeNotifier {
  void notify() => notifyListeners();
}

class _PaletteFluidPainter extends CustomPainter {
  _PaletteFluidPainter(this.s, Listenable repaint, this.shader)
    : super(repaint: repaint);

  final _PaletteFluidBackgroundState s;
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
    if (shader == null) return;
    final w = size.width;
    final h = size.height;
    if (w <= 0 || h <= 0) return;
    shader
      ..setFloat(PaletteFluidUniforms.size, w)
      ..setFloat(PaletteFluidUniforms.size + 1, h)
      ..setFloat(PaletteFluidUniforms.time, s._frameTimeMs / 1000);
    for (var i = 0; i < 12; i++) {
      shader.setFloat(PaletteFluidUniforms.color0 + i, s._colorBuffer[i]);
    }
    for (var i = 0; i < 3; i++) {
      shader.setFloat(PaletteFluidUniforms.random + i, s._randomValues[i]);
    }
    for (var i = 0; i < 4; i++) {
      shader.setFloat(PaletteFluidUniforms.flowParams + i, s._flowParams[i]);
    }
    shader.setFloat(PaletteFluidUniforms.dither, 1);
    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(_PaletteFluidPainter oldDelegate) => false;
}
