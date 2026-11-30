// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../fluid_mesh.dart';

double _clamp01(double x) => x.clamp(0.0, 1.0).toDouble();

double _randomRange(math.Random r, double min, double max) =>
    r.nextDouble() * (max - min) + min;

double _fract(double x) => x - x.floorToDouble();

double _noise(double x, double y) =>
    _fract(math.sin(x * 12.9898 + y * 78.233) * 43758.5453);

double _smoothNoise(double x, double y) {
  final x0 = x.floorToDouble();
  final y0 = y.floorToDouble();
  final x1 = x0 + 1;
  final y1 = y0 + 1;
  final xf = x - x0;
  final yf = y - y0;
  final u = xf * xf * (3 - 2 * xf);
  final v = yf * yf * (3 - 2 * yf);
  final n00 = _noise(x0, y0);
  final n10 = _noise(x1, y0);
  final n01 = _noise(x0, y1);
  final n11 = _noise(x1, y1);
  final nx0 = n00 * (1 - u) + n10 * u;
  final nx1 = n01 * (1 - u) + n11 * u;
  return nx0 * (1 - v) + nx1 * v;
}

List<double> _noiseGradient(double x, double y, [double epsilon = 0.001]) {
  final n1 = _smoothNoise(x + epsilon, y);
  final n2 = _smoothNoise(x - epsilon, y);
  final n3 = _smoothNoise(x, y + epsilon);
  final n4 = _smoothNoise(x, y - epsilon);
  final dx = (n1 - n2) / (2 * epsilon);
  final dy = (n3 - n4) / (2 * epsilon);
  final len = math.sqrt(dx * dx + dy * dy);
  if (len == 0) return [0.0, 0.0];
  return [dx / len, dy / len];
}

double _smoothstep(double edge0, double edge1, double x) {
  final t = _clamp01((x - edge0) / (edge1 - edge0));
  return t * t * (3 - 2 * t);
}
