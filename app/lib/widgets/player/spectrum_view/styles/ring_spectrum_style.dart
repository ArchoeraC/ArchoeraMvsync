// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// `ring`：环形频谱。
///
/// 播放页封面布局会通过 [SpectrumPaintContext.ring] 传入封面真实外轮廓
/// （普通圆角方形 / 黑胶正圆 / 磁带圆角矩形 / 整幅海报面板），柱子沿轮廓
/// 等距向外辐射，贴身环绕封面；没有封面几何的普通频谱槽（如单测直接挂
/// `SpectrumView(style: ring)`）仍回退为围绕画布中心的径向环，保证安全。
library;

import 'dart:math' as math;
import 'dart:ui' show PointMode;

import 'package:material_ui/material_ui.dart';

import 'spectrum_style.dart';

class RingSpectrumStyle extends SpectrumStyleRenderer {
  const RingSpectrumStyle();

  @override
  String get id => 'ring';

  @override
  SpectrumHost get host => SpectrumHost.cover;

  /// ring 没有统一的水平基线，不参与峰值保持线的横向描线。
  @override
  bool get drawsPeakLine => false;

  @override
  void paint(Canvas canvas, Size size, SpectrumPaintContext c) {
    if (c.usableLen <= 0) return;
    final ring = c.ring;
    if (ring != null) {
      _paintAroundCover(canvas, size, c, ring);
      return;
    }
    _paintFallback(canvas, size, c);
  }

  /// 沿封面轮廓向外绘制一圈频谱柱。
  void _paintAroundCover(
    Canvas canvas,
    Size size,
    SpectrumPaintContext c,
    SpectrumRingGeometry ring,
  ) {
    final outline = ring.outline;
    if (outline.width <= 0 || outline.height <= 0) return;
    final margin = math.min(
      (size.width - outline.width) / 2,
      (size.height - outline.height) / 2,
    );
    final stroke = math.max(1.5, math.min(c.barWidth, 8.0));
    final maxLen = margin - ring.gap - stroke - 1.0;
    if (maxLen <= 0.5) return;
    final radius = ring.cornerRadius
        .clamp(0.0, math.min(outline.width, outline.height) / 2)
        .toDouble();
    final perimeter =
        2 * math.max(0.0, outline.width - 2 * radius) +
        2 * math.max(0.0, outline.height - 2 * radius) +
        2 * math.pi * radius;
    if (perimeter <= 0) return;

    final slot = math.max(stroke + 2.2, 4.2);
    final bars = (perimeter / slot).round().clamp(48, 144);
    final paint = Paint()
      ..color = c.color
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    final points = <Offset>[];
    for (var i = 0; i < bars; i++) {
      final t = i / bars;
      final bin = (t * (c.usableLen - 1)).round().clamp(0, c.usableLen - 1);
      final raw = c.stereo[bin];
      if (!(raw > 0.015)) continue;
      final value = raw.clamp(0.0, 1.0).toDouble();
      final len = maxLen * value;
      if (len < 0.35) continue;
      final sample = _sampleRoundedRect(outline, radius, t * perimeter);
      final start = sample.point + sample.normal * (ring.gap + stroke / 2);
      points
        ..add(start)
        ..add(start + sample.normal * len);
    }
    if (points.isEmpty) return;
    canvas.drawPoints(PointMode.lines, points, paint);
  }

  /// 无封面几何时的兜底：围绕画布中心作径向柱状分布（旧行为）。
  void _paintFallback(Canvas canvas, Size size, SpectrumPaintContext c) {
    final usableLen = c.usableLen;
    if (usableLen <= 0) return;
    final center = Offset(size.width / 2, size.height / 2);
    final minSide = math.min(size.width, size.height);
    final inner = minSide * 0.22;
    final maxLen = minSide * 0.26;
    final bars = math.max(24, (usableLen / 2).round());
    final paint = Paint()
      ..color = c.color
      ..strokeWidth = math.max(1.5, math.min(c.barWidth, 8.0))
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < bars; i++) {
      final t = i / (bars - 1);
      final bin = ((t * (usableLen - 1))).round();
      final v = c.stereo[bin].clamp(0.0, 1.0);
      final angle = -math.pi / 2 + t * math.pi * 2;
      final dir = Offset(math.cos(angle), math.sin(angle));
      final p0 = center + dir * inner;
      final p1 = center + dir * (inner + maxLen * v);
      canvas.drawLine(p0, p1, paint);
    }
  }
}

class _RingSample {
  const _RingSample(this.point, this.normal);

  final Offset point;
  final Offset normal;
}

/// 圆角矩形轮廓按弧长参数采样（顺时针：上边 → 右上圆角 → 右边 → …）。
_RingSample _sampleRoundedRect(Rect rect, double r, double distance) {
  final w = rect.width;
  final h = rect.height;
  final straightW = math.max(0.0, w - 2 * r);
  final straightH = math.max(0.0, h - 2 * r);
  final arcLen = math.pi * r / 2;
  final segLen = [
    straightW,
    arcLen,
    straightH,
    arcLen,
    straightW,
    arcLen,
    straightH,
    arcLen,
  ];
  var d = distance;
  var idx = 0;
  while (idx < segLen.length - 1) {
    final len = segLen[idx];
    if (d <= len) break;
    d -= len;
    idx++;
  }
  switch (idx) {
    case 0:
      return _RingSample(
        Offset(rect.left + r + d, rect.top),
        const Offset(0, -1),
      );
    case 1:
      final center = Offset(rect.right - r, rect.top + r);
      final a = -math.pi / 2 + (r > 0 ? d / r : 0.0);
      final n = Offset(math.cos(a), math.sin(a));
      return _RingSample(center + n * r, n);
    case 2:
      return _RingSample(
        Offset(rect.right, rect.top + r + d),
        const Offset(1, 0),
      );
    case 3:
      final center = Offset(rect.right - r, rect.bottom - r);
      final a = r > 0 ? d / r : 0.0;
      final n = Offset(math.cos(a), math.sin(a));
      return _RingSample(center + n * r, n);
    case 4:
      return _RingSample(
        Offset(rect.right - r - d, rect.bottom),
        const Offset(0, 1),
      );
    case 5:
      final center = Offset(rect.left + r, rect.bottom - r);
      final a = math.pi / 2 + (r > 0 ? d / r : 0.0);
      final n = Offset(math.cos(a), math.sin(a));
      return _RingSample(center + n * r, n);
    case 6:
      return _RingSample(
        Offset(rect.left, rect.bottom - r - d),
        const Offset(-1, 0),
      );
    default:
      final center = Offset(rect.left + r, rect.top + r);
      final a = math.pi + (r > 0 ? d / r : 0.0);
      final n = Offset(math.cos(a), math.sin(a));
      return _RingSample(center + n * r, n);
  }
}
