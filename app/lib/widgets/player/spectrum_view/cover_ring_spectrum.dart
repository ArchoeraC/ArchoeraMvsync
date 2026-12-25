// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../spectrum_view.dart';

/// 把 `ring` 频谱画在封面外轮廓周围，并保持占位尺寸不变。
///
/// [size] 为分配给封面的总占位；[child] 的实际可见外轮廓缩放/居中到
/// [outlineSize]（各封面样式不同：普通圆角方形、黑胶正圆、磁带矩形）。
/// [SpectrumView] 铺满 [size] 画布，由 `RingSpectrumGeometry.outline`
/// 定位围绕的轮廓；柱子向外延伸到画布边缘仍有余量。
class CoverRingSpectrum extends StatelessWidget {
  const CoverRingSpectrum({
    super.key,
    required this.size,
    required this.outlineSize,
    required this.cornerRadius,
    required this.child,
    this.opacity = 0.65,
    this.gap = 4,
    this.enabled,
  });

  final Size size;
  final Size outlineSize;
  final double cornerRadius;
  final Widget child;
  final double opacity;
  final double gap;

  /// 独立启用开关（null 跟随全局「频谱」设置；迷你播放条用 `barSpectrum`）。
  final bool? enabled;

  @override
  Widget build(BuildContext context) {
    final outline = Rect.fromCenter(
      center: size.center(Offset.zero),
      width: outlineSize.width,
      height: outlineSize.height,
    );
    final geometry = SpectrumRingGeometry(
      outline: outline,
      cornerRadius: cornerRadius,
      gap: gap,
    );
    return SizedBox(
      width: size.width,
      height: size.height,
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: SpectrumView(
                height: size.height,
                style: SpectrumStyle.ring,
                ringGeometry: geometry,
                opacity: opacity,
                enabled: enabled,
              ),
            ),
          ),
          SizedBox(
            width: outlineSize.width,
            height: outlineSize.height,
            child: Center(child: child),
          ),
        ],
      ),
    );
  }
}
