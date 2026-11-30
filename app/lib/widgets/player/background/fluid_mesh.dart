// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 流体背景的**控制点网格**：上游 AMLL `MeshGradientRenderer` 的 5 组预设、
/// 随机控制点生成（`cp-generate`）、双三次 Hermite 求值与「一次性位移贴图烘焙」。
///
/// 上游每首歌新建一个 `BHPMesh`（随机 preset + subdiv=50），在 WebGL 顶点阶段
/// 做 Hermite 形变。本实现把该形变**前向栅格化**进一张 RG 位移贴图（texel 的
/// 位置 = 未 aspect 校正的 NDC `pos`，颜色 = 纹理坐标 `v_uv`），片元着色器
/// （`shaders/fluid.frag`）只做逆 aspect → 查表 → 旋转/缩放。
///
/// 这样每首歌只烘焙一次；窗口缩放不需重烘焙（aspect 在片元里补偿）。
library;

import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

part 'fluid_mesh/control_points.dart';
part 'fluid_mesh/noise.dart';
part 'fluid_mesh/presets.dart';
part 'fluid_mesh/warp_mesh.dart';

/// 位移贴图默认分辨率（正方形，边长像素）。
///
/// 上游用 subdiv=50 的顶点网格直接插值 `v_uv`（4~6 个控制点 → 150~250 个
/// 顶点/轴）；位移贴图需要覆盖同等精度的 UV 场。256 在高 DPI/大窗口下先被
/// 放大再采样，形变边缘会出现轻微折线；512 与上游网格密度匹配，且仍只占
/// 512×512×4 ≈ 1 MiB、每首歌烘焙一次，带来明显更平滑的流动边缘。
const int kFluidWarpResolution = 512;

/// 网格细分级别（对齐上游 `resetSubdivition(50)`）。
const int kFluidSubdiv = 50;
