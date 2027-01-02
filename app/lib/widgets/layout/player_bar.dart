// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/netease/track.dart';
import '../../services/playback/playback_notifier.dart';
import '../../services/lyrics/lyric_line.dart';
import '../../app/router.dart';
import '../../app/appearance_styles/appearance_style_registry.dart';
import '../../easter_egg/april_fools_state.dart';
import '../../services/source/source_platform.dart';
import '../../stores/app_prefs.dart';
import '../../stores/providers.dart';
import '../../stores/lyrics_provider.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_theme.dart';
import '../../utils/format.dart';
import '../list/cover_image.dart';
import '../player/bar_lyric_text.dart';
import '../player/bar_progress_fill.dart';
import '../player/bar_seek_area.dart';
import '../player/hover_volume_control.dart';
import '../player/playback_progress_slider.dart';
import '../player/queue_panel.dart';
import '../player/spectrum_view.dart';
import '../player/spectrum_view/styles/spectrum_style.dart';
import '../player/spectrum_view/styles/spectrum_style_registry.dart';
import '../common/toast.dart';
import '../common/anim.dart';
import '../common/glass_blur.dart';
import '../common/press_feedback.dart';

import 'package:archoera_mvsync/eta/icon/eta_icons.dart';

part 'player_bar/player_bar_view.dart';
part 'player_bar/player_bar_sections.dart';
part 'player_bar/player_bar_widgets.dart';

/// 停靠播放条顶部进度条高度。
const double kPlayerBarProgressHeight = 22;

/// 停靠播放条主体行高度（封面/控制/频谱）。
const double kPlayerBarMainRowHeight = 60;

/// 细条样式的停靠播放条总高度。
///
/// 壳层内容层按 `playerBarContentHeight` 做底部让位（`PlayerBarDockInset`），
/// 必须与实际布局高度一致，否则会出现「让位区空着」或「内容被条压住」。
const double kDockedPlayerBarHeight =
    kPlayerBarProgressHeight + kPlayerBarMainRowHeight;

/// 按进度样式取播放条内容高度（不含 SafeArea）。
///
/// `track` = 顶部细进度条 + 主体行；`fill` = 去掉细进度条，只保留主体行
/// （整条背景填充进度）。壳层底部让位必须用同一个值。
double playerBarContentHeight(String progressStyle) =>
    progressStyle == 'fill' ? kPlayerBarMainRowHeight : kDockedPlayerBarHeight;

/// 底部播放条（对齐原项目 PlayerBar.vue，应用壳常驻，§10.7）。
///
/// 布局：顶部进度条（拖动 seek，后端重启引擎）+
/// 主体行 = 左「封面 + 曲名/副标题」（点击展开全屏播放器）+ 播放控制
/// + 右「时间 + 迷你频谱」。
class PlayerBar extends ConsumerStatefulWidget {
  const PlayerBar({
    super.key,
    this.forceDocked = false,
    this.safeAreaBottom = true,
  });

  /// 强制停靠形态（竖屏/紧凑壳把播放条放在页面与底部导航之间，不使用悬浮胶囊）。
  final bool forceDocked;

  /// 是否应用底部安全区；紧凑壳中底部安全区由底部导航栏统一消费，传 false。
  final bool safeAreaBottom;

  @override
  ConsumerState<PlayerBar> createState() => _PlayerBarState();
}

/// 播放条渲染所需的播放状态快照（只含低频字段）。
///
/// 播放位置 / FFT 每 50ms 更新，由进度条与迷你信息区各自选择性订阅，
/// 不进本快照，避免整条播放条随之重建。
class _PlayerBarData {
  const _PlayerBarData({
    required this.notifier,
    required this.track,
    required this.title,
    required this.subtitle,
    required this.buffering,
    required this.playing,
    required this.hasSource,
    required this.hasQueue,
  });

  final PlaybackNotifier notifier;
  final Track? track;
  final String? title;
  final String? subtitle;
  final bool buffering;
  final bool playing;
  final bool hasSource;
  final bool hasQueue;

  /// 有内容 = 引擎源（在播/加载）或有恢复的现场（会话记忆恢复的暂停队列，
  /// source 为 null 但队列/位置就绪）：此时播放/切歌/打开播放页都应可用。
  bool get hasContent => hasSource || hasQueue;
}

class _PlayerBarState extends ConsumerState<PlayerBar> {
  /// 拖动中的进度（ms）；null = 跟随播放器实时位置。
  double? _dragMs;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: aprilFoolsActiveNotifier,
    // 奇怪的特效激活时重建播放条（上一首/下一首按钮互换）。
    builder: (BuildContext context, bool _, Widget? _) =>
        _buildPlayerBar(context),
  );

  void _setDragMs(double? value) {
    setState(() => _dragMs = value);
  }

  void _clearDragMs() {
    setState(() => _dragMs = null);
  }
}
