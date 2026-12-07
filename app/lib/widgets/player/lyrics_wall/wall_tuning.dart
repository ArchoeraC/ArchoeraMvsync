// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 新一代歌词墙的档位、时间常量与逐行跟随参数。
///
/// 与旧 `lyrics_amll` 并行的独立实现：这里不引用旧墙体库，便于验收后整体
/// 替换。观感目标沿用 docs/lyrics-amll-alignment.md，但内部模型重写为
/// 「时间轴 / 几何 / 运动 / 渲染」四层。
library;

import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:ui' show TextAlign;

import '../lyrics_shared/lyrics_bake_cache.dart';

/// 非激活行最大失焦半径（逻辑像素，对应 AMLL `blur(1+distance)` 的 5px 上限）。
const double kWallMaxBlurPx = 5.0;

/// 整层失焦的等效高斯 σ。
const double kWallPanelBlurSigma = kLyricsBakeBlurSigma;

/// 整层档稳态烘焙的降采样倍率（1/4 逻辑分辨率）。
const double kWallPanelBlurDownsample = kLyricsBakeDownsample;

/// 失焦画法档位。
enum WallBlurMode {
  /// 整层一次失焦：非激活行合成到同一离屏层后统一高斯。
  panel,

  /// 逐行失焦：每行独立 σ = `min(5, 1+距离)`，最贴 AMLL，也最吃 GPU。
  perLine,

  /// 轻量近似：放大 + 低透明重绘，不跑高斯。
  lite,

  /// 不失焦。
  off,
}

/// 用户可选的失焦档位。
enum WallBlurQuality {
  auto('auto'),
  fast('fast'),
  lite('lite'),
  quality('quality'),
  off('off');

  const WallBlurQuality(this.key);

  final String key;

  static WallBlurQuality parse(String? raw) {
    for (final q in values) {
      if (q.key == raw) return q;
    }
    return WallBlurQuality.auto;
  }
}

/// 诊断用环境变量：`ARCHOERA_LYRICS_BLUR=perline|panel|lite|off`。
WallBlurMode? wallBlurOverrideFrom(String? raw) {
  switch (raw?.trim().toLowerCase()) {
    case 'perline':
    case 'per-line':
    case 'per_line':
      return WallBlurMode.perLine;
    case 'panel':
      return WallBlurMode.panel;
    case 'lite':
      return WallBlurMode.lite;
    case 'off':
    case 'none':
    case '0':
      return WallBlurMode.off;
    default:
      return null;
  }
}

/// 进程启动时的环境变量覆盖（只读一次）。
final WallBlurMode? wallBlurOverride = wallBlurOverrideFrom(
  Platform.environment['ARCHOERA_LYRICS_BLUR'],
);

/// 解析最终生效的失焦画法。环境变量优先；仅 auto 吃自动降级。
WallBlurMode resolveWallBlurMode({
  required WallBlurQuality quality,
  WallBlurMode? override,
  required bool autoDegraded,
}) {
  if (override != null) return override;
  switch (quality) {
    case WallBlurQuality.off:
      return WallBlurMode.off;
    case WallBlurQuality.fast:
      return WallBlurMode.panel;
    case WallBlurQuality.lite:
      return WallBlurMode.lite;
    case WallBlurQuality.quality:
      return WallBlurMode.perLine;
    case WallBlurQuality.auto:
      return autoDegraded ? WallBlurMode.off : WallBlurMode.panel;
  }
}

/// 视口窗口余量比例与下限。
const double kWallWindowMarginRatio = 0.6;
const double kWallWindowMarginMinPx = 180.0;

/// 滚动预滚提前量（毫秒）——对齐 AMLL `applyScrollPreroll`。
const int kWallPrerollNoOverlapMs = 600;
const int kWallPrerollOverlapMs = 400;
const double kWallPrerollOverlapBoundary = 0.3;

/// 逐字行提前换行理想值（毫秒）。
const int kWallWordSwitchLeadMs = 500;

/// 激活淡入/淡出时间常数（秒）。
const double kWallActivateTauIn = 0.09;
const double kWallActivateTauOut = 0.15;

/// 失焦强度过渡时间常数（秒）。
const double kWallBlurTau = 0.22;

/// 手感档位：与旧引擎保持同一组预设名，但新墙只映射到跟随速度。
enum WallSpringPreset { balanced, smooth, responsive, jello, heavy }

/// 旧设置项的值到新预设的映射。
WallSpringPreset wallSpringPresetFrom(String raw) {
  switch (raw) {
    case 'smooth':
      return WallSpringPreset.smooth;
    case 'responsive':
      return WallSpringPreset.responsive;
    case 'jello':
      return WallSpringPreset.jello;
    case 'heavy':
      return WallSpringPreset.heavy;
    default:
      return WallSpringPreset.balanced;
  }
}

/// 级联延迟基准（毫秒）——锚点先行、向两侧逐行扩散。
const double kWallCascadeStepMs = 24;

/// 级联最多累计的行数（防止屏外行拖长总时长）。
const int kWallCascadeMaxSteps = 6;

/// 「挤压」允许消耗的视觉行距比例。
///
/// 级联延迟期间锚点会先走一段、把相邻行距压小——这是要保留的挤压感；
/// 但最多只能压掉这一比例，剩余部分留作安全间隙。行高很大（多行歌词 /
/// 大字号）时位移远超行距，必须缩短步长，否则会压到重叠。
const double kWallCascadeSqueezeRatio = 0.4;

/// 按换行位移与视觉行距反解安全的级联步长（毫秒）。
///
/// 位移为 `shiftPx` 时，延迟 `t` 内锚点最多前进
/// `shiftPx × (1 - e^(-t/τ))`；令其不超过
/// `visualGapPx × [kWallCascadeSqueezeRatio]`，即可保留挤压而不压穿行距。
/// 普通单行歌词（位移 ≈ 2.2em）仍取满 [kWallCascadeStepMs]；多行歌词 /
/// 大字号会自动缩短，极端情况下为 0（整墙同步，等同无级联）。
double wallCascadeStepMs({
  required double shiftPx,
  required double visualGapPx,
  required double tau,
}) {
  final budget = math.max(0.0, visualGapPx) * kWallCascadeSqueezeRatio;
  if (shiftPx <= 0 || shiftPx <= budget) return kWallCascadeStepMs;
  if (budget <= 0 || tau <= 0) return 0;
  final t = -tau * 1000 * math.log(1 - budget / shiftPx);
  return t.clamp(0.0, kWallCascadeStepMs);
}

/// 激活行的轻微放大比例（1 + 该值），营造「高亮行占位」的挤压感。
const double kWallActiveScaleBoost = 0.06;

/// 激活行推开相邻行的最大绘制偏移（像素），随距离指数衰减。
const double kWallActivePushPx = 2.0;

/// 行缩放（未激活 0.97 ↔ 激活 1.0）的水平锚点。
///
/// 歌词样式是声明式的：左对齐固定内容区左边、右对齐固定右边、居中固定
/// 视口中心，缩放时整行不会相对相邻行左右漂移。
double wallScaleAnchorX({
  required TextAlign align,
  required double width,
  required double contentInset,
}) {
  final maxWidth = math.max(40.0, width - contentInset);
  final left = (width - maxWidth) / 2;
  switch (align) {
    case TextAlign.left:
    case TextAlign.start:
    case TextAlign.justify:
      return left;
    case TextAlign.right:
    case TextAlign.end:
      return left + maxWidth;
    default:
      return width / 2;
  }
}

/// 行缩放（未激活 0.97 ↔ 激活 1.0）的纵向锚点。
///
/// 远离锚定位置（`align × 视口高`）时锚定朝向视口中心的边缘：上半区锚顶
/// 向下长、下半区锚底向上长，缩放不会伸出视口；接近锚定位置时用一行高度
/// 的过渡带连续收回到行中心。
///
/// **不能按 `cy` 相对锚定位置的正负做二选一硬切**：默认 [align] = 0.5 时
/// 激活行正好停在视口中心，硬切会让锚点在一帧内从行底翻到行顶，绘制中心
/// 瞬移 `(scale - 1) × 行高`，表现为「归位后向下顿挫一下」。这里用连续
/// 函数保证过渡带内没有台阶。
double wallScaleAnchorY({
  required double cy,
  required double height,
  required double viewHeight,
  required double align,
}) {
  final h = math.max(0.0, height);
  final vh = viewHeight > 0 ? viewHeight : h;
  final focus = vh * align.clamp(0.0, 1.0);
  final band = h > 0 ? h : 1.0;
  final t = ((cy - focus) / band).clamp(-1.0, 1.0);
  return cy + h / 2 * t;
}

/// 高速换行阈值（逐行跟随按该间隔收紧时间常数；仍保留逐行差分）。
const int kWallFastLineMs = 350;

/// 逐行纵向跟随参数：指数逼近目标，不含速度/过冲。
class WallFollowTuning {
  const WallFollowTuning({required this.tau});

  /// 位置逼近时间常数（秒）：越小跟得越紧，越大越柔和。
  final double tau;
}

/// 各档位的跟随时间常数（秒）。
///
/// 保留原弹簧预设作为「手感档位」，但只映射到逼近速度：`jello` 不会
/// 再抖动，只是略软的跟随。
const double kWallFollowTauSmooth = 0.18;
const double kWallFollowTauResponsive = 0.09;
const double kWallFollowTauJello = 0.15;
const double kWallFollowTauHeavy = 0.22;
const double kWallFollowTauBalanced = 0.13;

/// 解析逐行跟随参数：换行越密跟得越紧；seek 直接快速追上。
WallFollowTuning resolveWallFollow({
  required WallSpringPreset preset,
  required bool seeking,
  required bool interlude,
  int? intervalMs,
  bool endOfSong = false,
  double shiftPx = 0,
  double viewH = 0,
}) {
  if (seeking) {
    return const WallFollowTuning(tau: 0.1);
  }
  final base = switch (preset) {
    WallSpringPreset.smooth => kWallFollowTauSmooth,
    WallSpringPreset.responsive => kWallFollowTauResponsive,
    WallSpringPreset.jello => kWallFollowTauJello,
    WallSpringPreset.heavy => kWallFollowTauHeavy,
    WallSpringPreset.balanced => kWallFollowTauBalanced,
  };
  if (interlude || endOfSong) {
    return WallFollowTuning(tau: base * 1.4);
  }
  final interval = intervalMs ?? 0;
  if (interval > 0 && interval <= kWallFastLineMs) {
    // 密集换行：收紧时间常数缩短追赶时间（仍是逐行跟随 + 级联）。
    return WallFollowTuning(tau: base * 0.75);
  }
  // 跨屏/远距离跳转：先慢后快容易拖影，这里直接用更快的跟随。
  if (viewH > 0 && shiftPx.abs() > viewH * 0.4) {
    return const WallFollowTuning(tau: 0.11);
  }
  return WallFollowTuning(tau: base);
}
