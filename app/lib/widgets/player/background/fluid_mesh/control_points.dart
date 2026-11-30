// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../fluid_mesh.dart';

/// 单个控制点（位置 + u/v 切线，切线已含角度与缩放）。
class FluidControlPoint {
  const FluidControlPoint({
    required this.x,
    required this.y,
    required this.ux,
    required this.uy,
    required this.vx,
    required this.vy,
  });

  final double x;
  final double y;
  final double ux;
  final double uy;
  final double vx;
  final double vy;
}

/// 控制点预设（上游 `ControlPointConf` 语义：角度为度、缩放为倍数）。
class FluidControlPointPreset {
  FluidControlPointPreset(this.width, this.height, this.conf);

  final int width;
  final int height;
  final List<FluidControlPointConf> conf;
}

/// 预设里的单条控制点配置。
class FluidControlPointConf {
  FluidControlPointConf(
    this.cx,
    this.cy,
    this.x,
    this.y, [
    this.ur = 0,
    this.vr = 0,
    this.up = 1,
    this.vp = 1,
  ]);

  final int cx;
  final int cy;
  final double x;
  final double y;

  /// u/v 切线角度（度）。
  final double ur;
  final double vr;

  /// u/v 切线缩放倍数。
  final double up;
  final double vp;
}

void _smoothifyControlPoints(
  List<FluidControlPointConf> conf,
  int w,
  int h, {
  int iterations = 2,
  double factor = 0.5,
  double factorIterationModifier = 0.1,
}) {
  var grid = List.generate(h, (j) => List.generate(w, (i) => conf[j * w + i]));
  var f = factor;
  const kernel = [1, 2, 1, 2, 4, 2, 1, 2, 1];
  const kernelSum = 16.0;

  for (var iter = 0; iter < iterations; iter++) {
    final newGrid = List.generate(
      h,
      (j) => List.generate(w, (i) => grid[j][i]),
    );
    for (var j = 0; j < h; j++) {
      for (var i = 0; i < w; i++) {
        if (i == 0 || i == w - 1 || j == 0 || j == h - 1) continue;
        var sumX = 0.0, sumY = 0.0;
        var sumUR = 0.0, sumVR = 0.0, sumUP = 0.0, sumVP = 0.0;
        for (var dj = -1; dj <= 1; dj++) {
          for (var di = -1; di <= 1; di++) {
            final weight = kernel[(dj + 1) * 3 + (di + 1)];
            final nb = grid[j + dj][i + di];
            sumX += nb.x * weight;
            sumY += nb.y * weight;
            sumUR += nb.ur * weight;
            sumVR += nb.vr * weight;
            sumUP += nb.up * weight;
            sumVP += nb.vp * weight;
          }
        }
        final cur = grid[j][i];
        newGrid[j][i] = _p(
          i,
          j,
          cur.x * (1 - f) + (sumX / kernelSum) * f,
          cur.y * (1 - f) + (sumY / kernelSum) * f,
          cur.ur * (1 - f) + (sumUR / kernelSum) * f,
          cur.vr * (1 - f) + (sumVR / kernelSum) * f,
          cur.up * (1 - f) + (sumUP / kernelSum) * f,
          cur.vp * (1 - f) + (sumVP / kernelSum) * f,
        );
      }
    }
    grid = newGrid;
    f = _clamp01(f + factorIterationModifier);
  }

  for (var j = 0; j < h; j++) {
    for (var i = 0; i < w; i++) {
      conf[j * w + i] = grid[j][i];
    }
  }
}

/// 随机控制点生成（对齐上游 `generateControlPoints`）。
FluidControlPointPreset generateFluidControlPoints(
  int width,
  int height, {
  math.Random? random,
}) {
  final r = random ?? math.Random();
  final variationFraction = _randomRange(r, 0.4, 0.6);
  final normalOffset = _randomRange(r, 0.3, 0.6);
  const blendFactor = 0.8;
  final smoothIters = _randomRange(r, 3, 5).floor();
  final smoothFactor = _randomRange(r, 0.2, 0.3);
  final smoothModifier = _randomRange(r, -0.1, -0.05);

  final w = width;
  final h = height;
  final conf = <FluidControlPointConf>[];
  final dx = w == 1 ? 0.0 : 2 / (w - 1);
  final dy = h == 1 ? 0.0 : 2 / (h - 1);

  for (var j = 0; j < h; j++) {
    for (var i = 0; i < w; i++) {
      final baseX = (w == 1 ? 0.0 : i / (w - 1)) * 2 - 1;
      final baseY = (h == 1 ? 0.0 : j / (h - 1)) * 2 - 1;
      final isBorder = i == 0 || i == w - 1 || j == 0 || j == h - 1;
      final pertX = isBorder
          ? 0.0
          : _randomRange(r, -variationFraction * dx, variationFraction * dx);
      final pertY = isBorder
          ? 0.0
          : _randomRange(r, -variationFraction * dy, variationFraction * dy);
      var x = baseX + pertX;
      var y = baseY + pertY;
      final ur = isBorder ? 0.0 : _randomRange(r, -60, 60);
      final vr = isBorder ? 0.0 : _randomRange(r, -60, 60);
      final up = isBorder ? 1.0 : _randomRange(r, 0.8, 1.2);
      final vp = isBorder ? 1.0 : _randomRange(r, 0.8, 1.2);

      if (!isBorder) {
        final uNorm = (baseX + 1) / 2;
        final vNorm = (baseY + 1) / 2;
        final grad = _noiseGradient(uNorm, vNorm, 0.001);
        var offsetX = grad[0] * normalOffset;
        var offsetY = grad[1] * normalOffset;
        final distToBorder = math.min(
          math.min(uNorm, 1 - uNorm),
          math.min(vNorm, 1 - vNorm),
        );
        final weight = _smoothstep(0, 1.0, distToBorder);
        offsetX *= weight;
        offsetY *= weight;
        x = x * (1 - blendFactor) + (x + offsetX) * blendFactor;
        y = y * (1 - blendFactor) + (y + offsetY) * blendFactor;
      }
      conf.add(_p(i, j, x, y, ur, vr, up, vp));
    }
  }

  _smoothifyControlPoints(
    conf,
    w,
    h,
    iterations: smoothIters,
    factor: smoothFactor,
    factorIterationModifier: smoothModifier,
  );
  return FluidControlPointPreset(w, h, conf);
}

/// 随机挑选一个预设（对齐上游：20% 概率随机生成 6×6，否则从 5 组预设里选）。
FluidControlPointPreset pickFluidControlPoints({math.Random? random}) {
  final r = random ?? math.Random();
  if (r.nextDouble() > 0.8) return generateFluidControlPoints(6, 6, random: r);
  return kFluidControlPointPresets[r.nextInt(kFluidControlPointPresets.length)];
}

/// 由预设构建控制点网格（应用角度 → 切线、缩放 → 切线模长）。
List<FluidControlPoint> buildFluidControlPoints(
  FluidControlPointPreset preset,
) {
  final w = preset.width;
  final h = preset.height;
  final uPower = w > 1 ? 2 / (w - 1) : 0.0;
  final vPower = h > 1 ? 2 / (h - 1) : 0.0;
  final points = List<FluidControlPoint>.filled(w * h, _zero);
  for (final cp in preset.conf) {
    final uRot = cp.ur * math.pi / 180;
    final vRot = cp.vr * math.pi / 180;
    final uScale = uPower * cp.up;
    final vScale = vPower * cp.vp;
    points[cp.cy * w + cp.cx] = FluidControlPoint(
      x: cp.x,
      y: cp.y,
      ux: math.cos(uRot) * uScale,
      uy: math.sin(uRot) * uScale,
      vx: -math.sin(vRot) * vScale,
      vy: math.cos(vRot) * vScale,
    );
  }
  return points;
}

const FluidControlPoint _zero = FluidControlPoint(
  x: 0,
  y: 0,
  ux: 0,
  uy: 0,
  vx: 0,
  vy: 0,
);
