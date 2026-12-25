// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 频谱渲染样式契约与只读绘制上下文。
///
/// 样式按模块拆分，通过注册表接入；新增样式不再修改
/// `spectrum_view_painter.dart` 的渲染分支。
library;

import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

/// ring 样式围绕封面轮廓绘制时的几何规格（画布坐标）。
///
/// [outline] 是封面可见外轮廓（圆角矩形；正圆即圆角半径 = 短边一半），
/// 画笔沿轮廓等距采样并朝外画柱；[gap] 为轮廓到柱起点的间隙。
class SpectrumRingGeometry {
  const SpectrumRingGeometry({
    required this.outline,
    required this.cornerRadius,
    this.gap = 4,
  });

  final Rect outline;
  final double cornerRadius;
  final double gap;

  @override
  bool operator ==(Object other) =>
      other is SpectrumRingGeometry &&
      other.outline == outline &&
      other.cornerRadius == cornerRadius &&
      other.gap == gap;

  @override
  int get hashCode => Object.hash(outline, cornerRadius, gap);
}

/// 一帧频谱绘制所需的只读快照。
class SpectrumPaintContext {
  const SpectrumPaintContext({
    required this.stereo,
    required this.usableLen,
    required this.barWidth,
    required this.radius,
    required this.color,
    this.ring,
  });

  /// 双声道拼接后的频谱（左声道倒序 + 右声道正序）。
  final Float64List stereo;

  /// [stereo] 中有效 bin 数。
  final int usableLen;

  /// 单根 bar 宽度（px）；波形样式复用为 stroke 宽度基准。
  final double barWidth;

  /// bar 圆角（px）。
  final double radius;

  /// 绘制颜色（含整体不透明度）。
  final Color color;

  /// ring 样式专用：封面轮廓与环绕几何；其余样式忽略。
  final SpectrumRingGeometry? ring;
}

/// 声明式显示频带窗口：把引擎事件的 `[sourceMinHz, sourceMaxHz]` 对数带
/// 重采样到样式自己的显示窗口（只在显示层做映射，不改变引擎分析）。
///
/// 例：旧版频谱的 `minHz=80 / maxHz=2000 / binsPerChannel=128 /
/// skipLowBins=8`（80–2kHz 对数轴、跳过最低 8 带、每声道显示 120 柱）。
class SpectrumBandView {
  const SpectrumBandView({
    required this.minHz,
    required this.maxHz,
    required this.binsPerChannel,
    this.skipLowBins = 0,
  }) : assert(minHz > 0),
       assert(maxHz > minHz),
       assert(binsPerChannel > 0),
       assert(skipLowBins >= 0 && skipLowBins < binsPerChannel);

  /// 显示窗口对数轴下限（Hz）。
  final double minHz;

  /// 显示窗口对数轴上限（Hz）。
  final double maxHz;

  /// 显示窗口完整对数轴的频带数（未跳过前）。
  final int binsPerChannel;

  /// 从对数轴最低端跳过的频带数（旧版 `skipLow=8`，去掉极低频噪声）。
  final int skipLowBins;

  /// 实际显示/参与绘制的每声道频带数。
  int get visibleBinsPerChannel => binsPerChannel - skipLowBins;
}

/// 声明式显示响应：把引擎事件的归一化显示值折算成样式自己的高度。
///
/// 引擎显示值把 `-60..0 dB` 线性映射到 `[0,1]`；[dbOffset] 叠加在归一化
/// 值上（等价于在 dB 域平移 `dbOffset`），[noiseFloor] 以下的输出归零。
/// 静音（0）始终保持 0，避免偏移把静音抬成低矮底噪。
class SpectrumResponseSpec {
  const SpectrumResponseSpec({this.dbOffset = 0, this.noiseFloor = 0});

  /// 显示值 dB 偏移（正值更高，如旧版相对 v2 默认量程约 +5.7dB）。
  final double dbOffset;

  /// 归一化噪声门限（≤ 该值归零）。
  final double noiseFloor;

  /// 应用到单个归一化显示值 `v ∈ [0,1]`。
  double apply(double v) {
    if (!(v > 0)) return 0;
    final shifted = v + dbOffset / 60.0;
    if (shifted <= noiseFloor || shifted <= 0) return 0;
    return shifted >= 1 ? 1 : shifted;
  }
}

/// 一种频谱样式的声明式显示规格：频带窗口 + 响应。
class SpectrumDisplaySpec {
  const SpectrumDisplaySpec({
    required this.band,
    this.response = const SpectrumResponseSpec(),
  });

  final SpectrumBandView band;
  final SpectrumResponseSpec response;
}

/// 频谱样式声明的落点宿主。
///
/// - [band]：普通横向频谱槽（播放页底栏 / Vutron 底部）；
/// - [cover]：贴身环绕播放页封面轮廓（需要布局声明支持，见
///   `PlayerLayout.supportsCoverSpectrum`）。
enum SpectrumHost { band, cover }

/// 一种频谱可视化样式。
abstract class SpectrumStyleRenderer {
  const SpectrumStyleRenderer();

  /// 偏好里的稳定 id（须登记到 `spectrumStyles`）。
  String get id;

  /// 样式期望的频谱宿主（声明式；播放页按此解析落点，不判断具体样式 id）。
  SpectrumHost get host => SpectrumHost.band;

  /// 声明式显示窗口/响应；null 表示直接原样绘制引擎事件的 128 带全频带。
  SpectrumDisplaySpec? get display => null;

  /// 是否参与峰值保持线的水平描线（ring 等非水平样式可关闭）。
  bool get drawsPeakLine => true;

  /// 在 [canvas] 上绘制一帧频谱。
  void paint(Canvas canvas, Size size, SpectrumPaintContext c);
}
