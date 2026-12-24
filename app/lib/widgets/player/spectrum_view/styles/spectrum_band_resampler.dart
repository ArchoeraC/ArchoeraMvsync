// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 声明式显示频带的重采样器（显示层，纯函数表）。
///
/// 引擎事件固定下发 128 个对数带（默认 40–16k）；样式可通过
/// [SpectrumDisplaySpec] 声明自己的显示窗口，本类把源频带按对数频率插值到
/// 样式的显示频带并应用响应。映射索引在构造时一次算好，逐帧零分配。
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'spectrum_style.dart';

/// 源对数带 → 样式显示频带的重采样器。
class SpectrumBandResampler {
  SpectrumBandResampler({
    required this.sourceBins,
    required this.sourceMinHz,
    required this.sourceMaxHz,
    required this.band,
  }) : visibleBins = band.visibleBinsPerChannel,
       _lo = Int32List(band.visibleBinsPerChannel),
       _hi = Int32List(band.visibleBinsPerChannel),
       _frac = Float64List(band.visibleBinsPerChannel) {
    _buildTable();
  }

  /// 源频带数（当前事件契约 = 128）。
  final int sourceBins;

  /// 源对数带下限/上限（Hz，来自事件 `min_hz` / `max_hz`）。
  final double sourceMinHz;
  final double sourceMaxHz;

  /// 声明的显示窗口。
  final SpectrumBandView band;

  /// 每声道实际输出频带数。
  final int visibleBins;

  final Int32List _lo;
  final Int32List _hi;
  final Float64List _frac;

  void _buildTable() {
    final hasSourceRange =
        sourceBins > 1 && sourceMinHz > 0 && sourceMaxHz > sourceMinHz;
    final srcLog = hasSourceRange ? math.log(sourceMaxHz / sourceMinHz) : 0.0;
    final bandLog = math.log(band.maxHz / band.minHz);

    for (var j = 0; j < visibleBins; j++) {
      // 旧版对数轴：第 j 个显示带对应完整对数轴的 (skipLowBins + j)。
      final axisIndex = band.skipLowBins + j;
      double pos = 0;
      if (hasSourceRange && srcLog > 0) {
        final centerHz =
            band.minHz *
            math.exp(bandLog * (axisIndex + 0.5) / band.binsPerChannel);
        pos = math.log(centerHz / sourceMinHz) / srcLog * sourceBins - 0.5;
      }
      if (!pos.isFinite) pos = 0;
      if (pos <= 0) {
        _lo[j] = 0;
        _hi[j] = 0;
        _frac[j] = 0;
      } else if (pos >= sourceBins - 1) {
        _lo[j] = sourceBins - 1;
        _hi[j] = sourceBins - 1;
        _frac[j] = 0;
      } else {
        final lo = pos.floor();
        _lo[j] = lo;
        _hi[j] = lo + 1;
        _frac[j] = pos - lo;
      }
    }
  }

  /// 把单声道 [src] 重采样到 [dst]（长度须为 [visibleBins]），并应用
  /// [response]（null = 原样）。
  void resample(
    Float64List src,
    Float64List dst,
    SpectrumResponseSpec? response,
  ) {
    assert(dst.length >= visibleBins, '输出缓冲长度不足');
    for (var j = 0; j < visibleBins; j++) {
      final lo = _lo[j];
      final hi = _hi[j];
      final frac = _frac[j];
      var v = frac == 0 ? src[lo] : src[lo] * (1 - frac) + src[hi] * frac;
      if (response != null) v = response.apply(v);
      dst[j] = v;
    }
  }
}
