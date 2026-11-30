// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../fluid_background.dart';

/// 低频脉冲频段与权重（对齐上游 `audioFeatures.ts` 的 `getBassPulse`）。
const double _kBassMinFreq = 80;
const double _kBassMaxFreq = 180;
const double _kBassThreshold = 0.16;
const double _kBassGain = 2.2;
const double _kBassCurve = 1.05;
const double _kBassPeakMix = 0.45;
const double _kBassHighBinWeight = 0.65;
const double _kFftMinFreq = 80;
const double _kFftMaxFreq = 2000;
const int _kFftBins = 128;

/// 上游 `getBassPulse`：从 128 段对数频谱（双声道）提取 80~180Hz 脉冲强度 0~1。
double fluidBassPulse(List<double> left, List<double> right) {
  if (left.isEmpty || right.isEmpty) return 0;
  final start = _bassBinStart;
  final end = _bassBinEnd;
  if (start >= end) return 0;

  var sum = 0.0;
  var peak = 0.0;
  var weightSum = 0.0;
  final count = end - start;
  for (var i = start; i < end; i++) {
    final position = count <= 1 ? 0.0 : (i - start) / (count - 1);
    final weight = 1 - position * (1 - _kBassHighBinWeight);
    final value =
        ((i < left.length ? left[i] : 0.0) +
            (i < right.length ? right[i] : 0.0)) /
        2;
    sum += value * value * weight;
    peak = math.max(peak, value);
    weightSum += weight;
  }
  final rms = math.sqrt(sum / math.max(1, weightSum));
  final energy = rms * (1 - _kBassPeakMix) + peak * _kBassPeakMix;
  final normalized = math.max(
    0,
    (energy - _kBassThreshold) / (1 - _kBassThreshold),
  );
  return _clamp01(math.pow(normalized, _kBassCurve).toDouble() * _kBassGain);
}

double _binEdge(int index) {
  final logMin = math.log(_kFftMinFreq);
  final logMax = math.log(_kFftMaxFreq);
  return math.exp(logMin + (logMax - logMin) * index / _kFftBins);
}

final int _bassBinStart = () {
  for (var i = 0; i < _kFftBins; i++) {
    final lo = _binEdge(i);
    final hi = _binEdge(i + 1);
    if (hi > _kBassMinFreq && lo < _kBassMaxFreq) return i;
  }
  return 0;
}();

final int _bassBinEnd = () {
  var end = 0;
  for (var i = 0; i < _kFftBins; i++) {
    final lo = _binEdge(i);
    final hi = _binEdge(i + 1);
    if (hi > _kBassMinFreq && lo < _kBassMaxFreq) end = i + 1;
  }
  return end;
}();
