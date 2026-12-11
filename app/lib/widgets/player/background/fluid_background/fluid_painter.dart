// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../fluid_background.dart';

class _FluidPainter extends CustomPainter {
  _FluidPainter(this.s, Listenable repaint, this.shader)
    : super(repaint: repaint);

  final _FluidBackgroundState s;
  final ui.FragmentShader? shader;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    if (w <= 0 || h <= 0) return;
    final scale = s._renderScale;
    // 默认（scale≈1）：直绘。scale≠1 时先画进低/高分辨率离屏再缩放贴回。
    if ((scale < 0.999 || scale > 1.001) &&
        paintScaledOffscreen(
          canvas: canvas,
          size: size,
          // 逻辑尺寸 × DPR × renderScale 才是上游的物理像素画布尺寸。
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
    final w = size.width;
    final h = size.height;
    if (w <= 0 || h <= 0) return;

    // 着色器不可用 / 尚无可绘制状态：退化为最新预烘焙封面直铺。
    final shader = this.shader;
    if (shader == null || s._states.isEmpty) {
      _paintFallback(canvas, size);
      return;
    }
    final angle = (s._frameTimeMs / 10000 + s._volume) * 2;
    final sinAngle = math.sin(angle);
    final cosAngle = math.cos(angle);
    for (final state in s._states) {
      shader.setFloat(FluidUniforms.size, w);
      shader.setFloat(FluidUniforms.size + 1, h);
      shader.setFloat(FluidUniforms.aspect, w / h);
      shader.setFloat(FluidUniforms.volume, s._volume);
      shader.setFloat(FluidUniforms.sinAngle, sinAngle);
      shader.setFloat(FluidUniforms.cosAngle, cosAngle);
      shader.setFloat(
        FluidUniforms.alpha,
        _easeInOutSine(_clamp01(state.alpha)),
      );
      // 必须显式 bilinear：`setImageSampler` 默认 FilterQuality.none（最近邻），
      // 会把 32×32 封面与位移贴图放大成色块/折线；上游 WebGL 两张纹理都是
      // LINEAR。这是流体观感明显粗糙的主因。
      shader.setImageSampler(
        FluidUniforms.samplerWarp,
        state.warp,
        filterQuality: FilterQuality.low,
      );
      shader.setImageSampler(
        FluidUniforms.samplerCover,
        state.cover,
        filterQuality: FilterQuality.low,
      );
      canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
    }
  }

  void _paintFallback(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    for (final state in s._states) {
      final a = _easeInOutSine(_clamp01(state.alpha));
      if (a <= 0.001) continue;
      _drawCover(canvas, rect, state.cover, a);
    }
    final staticCover = s._staticCover;
    if (s._states.isEmpty && staticCover != null) {
      _drawCover(canvas, rect, staticCover, 1);
    }
  }

  void _drawCover(Canvas canvas, Rect rect, ui.Image img, double alpha) {
    final paint = Paint()..filterQuality = FilterQuality.low;
    drawWithAlpha(
      canvas,
      rect,
      alpha,
      () => drawImageFilling(canvas, rect, img, paint),
    );
  }

  @override
  bool shouldRepaint(_FluidPainter oldDelegate) => false;
}
