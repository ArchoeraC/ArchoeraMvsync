// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// `legacy`：旧版频谱效果（80–2000Hz、每声道 120 柱、+5.7dB 旧量程）。
///
/// 声明式样式：显示窗口与响应由 [display] 声明，柱形复用 [paintBottomBars]。
/// 数据仍来自当前 v2 引擎事件（128 带 40–16k），不恢复 v1 的 `libfft` FFI /
/// 拉 PCM 路径；详见 docs/spectrum-analyzer.md §7.4。
library;

import 'package:material_ui/material_ui.dart';

import 'spectrum_paint_helpers.dart';
import 'spectrum_style.dart';

class LegacySpectrumStyle extends SpectrumStyleRenderer {
  const LegacySpectrumStyle();

  @override
  String get id => 'legacy';

  @override
  SpectrumDisplaySpec get display => const SpectrumDisplaySpec(
    // 旧版对数轴 80–2000Hz、128 带；显示时按旧实现跳过最低 8 带（skipLow）。
    band: SpectrumBandView(
      minHz: 80,
      maxHz: 2000,
      binsPerChannel: 128,
      skipLowBins: 8,
    ),
    // 旧版 2·|X|/N（Hamming 相干增益 ≈0.54）相对 v2 默认 0.28 量程约
    // +20·log10(0.54/0.28) ≈ +5.7dB，叠加旧版 0.04 归一化噪声门限。
    response: SpectrumResponseSpec(dbOffset: 5.7, noiseFloor: 0.04),
  );

  @override
  void paint(Canvas canvas, Size size, SpectrumPaintContext c) =>
      paintBottomBars(canvas, size, c);
}
