// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 歌词墙一帧的只读输入：状态层写入，渲染层消费。
///
/// 位置按行提供：[y] 是每行当前屏幕中心（逐行跟随的实时值），渲染层直接
/// 读取即可；[offset] 只是锚点行相对自然中心的偏移，供诊断/窗口计算用。
library;

import 'package:material_ui/material_ui.dart';

import '../../../services/lyrics/lyric_line.dart';
import '../lyrics_shared/lyrics_duet.dart';
import '../lyrics_shared/lyrics_paragraph_cache.dart';
import '../lyrics_shared/lyrics_fragment_render.dart';
import '../lyrics_shared/lyrics_balance_cache.dart';
import 'wall_bake.dart';
import 'wall_geometry.dart';
import 'wall_motion.dart';
import 'wall_timeline.dart';
import 'wall_tuning.dart';

/// 一帧的渲染上下文。
class WallFrame {
  List<LyricGroup> groups = const [];
  WallTimeline? timeline;
  WallGeometry? geometry;

  int positionMs = 0;
  int active = -1;
  int anchor = -1;
  int winStart = 0;
  int winEnd = 0;

  /// 每行当前屏幕中心（逐行跟随实时值；长度 = 歌词行数）。
  ///
  /// 不要在状态层另存一份快照——painter 与滚动动画必须读同一个列表，
  /// 否则换行后整墙会按旧位置绘制（表现为歌词区空白）。
  List<double> y = const [];

  /// 锚点行相对自然中心的偏移（诊断 / 窗口计算；不是整墙唯一位置来源）。
  double offset = 0;

  double yAt(int index) => index >= 0 && index < y.length ? y[index] : 0;
  double width = 0;
  double height = 0;
  double align = 0.5;

  double fontSize = 18;
  String? fontFamily;
  FontWeight fontWeight = FontWeight.w600;
  Color played = const Color(0xFFFFFFFF);
  Color unplayed = const Color(0xFFFFFFFF);
  double inactiveAlpha = 0.45;
  double wordFadeWidth = 0.5;
  TextAlign textAlign = TextAlign.center;

  /// 对唱声部布局（切歌时由状态层按 groups 重建）。
  LyricsDuetPlan duet = LyricsDuetPlan.none;

  bool wordSweep = true;
  bool hidePassed = false;
  bool showTranslation = true;
  bool showRomanization = false;
  bool enableScale = true;
  bool edgeFade = false;
  bool userScrolling = false;

  WallBlurMode blurMode = WallBlurMode.panel;
  double blurStrength = 0;

  /// 设备像素比（烘焙按物理分辨率栅格）。
  double dpr = 1;

  /// 是否允许使用稳态逐行烘焙（诊断可关）。
  bool bakeEnabled = true;

  /// 整墙逐行运动/过渡是否已静止（状态层逐帧维护）。
  bool staticIdle = false;

  /// 整层失焦强度是否已到目标（状态层逐帧维护）。
  bool blurStrengthSettled = false;

  /// 上一帧是否走了烘焙贴图路径（诊断/测试）。
  bool lastFrameBaked = false;

  final WallVisuals visuals = WallVisuals();
  final LyricsParagraphCache cache = LyricsParagraphCache();
  final LyricsFragmentCache fragCache = LyricsFragmentCache();
  final LyricsFragmentCache transFragCache = LyricsFragmentCache();
  final LyricsFragmentCache romaFragCache = LyricsFragmentCache();
  final LyricsBalanceCache balanceCache = LyricsBalanceCache();
  final WallBake bake = WallBake();

  bool get ready => geometry != null && groups.isNotEmpty;

  void clearCaches() {
    cache.clear();
    fragCache.clear();
    transFragCache.clear();
    romaFragCache.clear();
    balanceCache.clear();
    bake.dispose();
  }
}
