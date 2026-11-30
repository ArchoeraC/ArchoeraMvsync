// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../fluid_background.dart';

/// 流体背景最终只用 `kFluidCoverSize`（32×32）纹理；解码到 64 做一次廉价
/// 超采样即可，**绝不能**整幅解码（`processFluidCover` 会把整幅 RGBA 读出来）。
const int kFluidCoverDecodePx = 64;

/// 低频脉冲的 attack / decay 平滑系数（对齐上游 `BASS_ATTACK` / `BASS_DECAY`）。
const double kFluidBassAttack = 0.45;
const double kFluidBassDecay = 0.14;

/// 低频音量映射常量（对齐上游 `toAmllLowFreqVolume`：`1 + pulse * 2.4`）。
const double kFluidVolumeBase = 1;
const double kFluidVolumeRange = 2.4;

/// 流体离屏渲染尺寸（**物理像素**）。
///
/// 上游 `BaseRenderer` 用 `clientWidth * devicePixelRatio * renderScale` 设置
/// 画布物理尺寸；若这里只按逻辑像素算，高 DPI 屏上的实际分辨率会低一个 DPR
/// 倍（视觉明显更糊）。逻辑尺寸 × DPR × renderScale 才与上游同档。
({int width, int height}) fluidRenderSize(
  double logicalWidth,
  double logicalHeight,
  double devicePixelRatio,
  double renderScale,
) {
  int axis(double value) =>
      math.max(1, (value * devicePixelRatio * renderScale).round());
  return (width: axis(logicalWidth), height: axis(logicalHeight));
}

double _clamp01(double v) => v.clamp(0.0, 1.0).toDouble();

double _easeInOutSine(double x) => -(math.cos(math.pi * x) - 1) / 2;

/// 单个曲目状态的（位移图 + 预烘焙封面 + 淡入 alpha）。
class _FluidState {
  _FluidState({required this.warp, required this.cover});

  final ui.Image warp;
  final ui.Image cover;
  double alpha = 0;
}
