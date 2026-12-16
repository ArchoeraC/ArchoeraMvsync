// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../player_bar.dart';

extension _PlayerBarView on _PlayerBarState {
  /// 读取渲染所需的播放状态快照（选择性订阅低频字段）。
  _PlayerBarData _readBarData() {
    return _PlayerBarData(
      notifier: ref.read(playbackProvider.notifier),
      track: ref.watch(playbackProvider.select((s) => s.track)),
      title: ref.watch(playbackProvider.select((s) => s.title)),
      subtitle: ref.watch(playbackProvider.select((s) => s.subtitle)),
      buffering: ref.watch(playbackProvider.select((s) => s.buffering)),
      playing: ref.watch(playbackProvider.select((s) => s.playing)),
      hasSource: ref.watch(playbackProvider.select((s) => s.source != null)),
      hasQueue: ref.watch(playbackProvider.select((s) => s.hasQueue)),
    );
  }

  Widget _buildPlayerBar(BuildContext context) {
    final theme = Theme.of(context);
    final prefs = ref.watch(appPrefsProvider);
    final data = _readBarData();
    final floating = prefs.floatingPlayerBar && !widget.forceDocked;
    // 图片背景风格（有效时）：播放条恢复毛玻璃——0.7 高不透明底色
    // + BackdropFilter 模糊（对齐原版 footer 播放栏 blur16）；纯色风格
    // 走实底，不包模糊层
    final imageMode = appearanceStyleFor(prefs.appearanceStyle)
        .effectiveImageBackground(prefs);
    // 播放条底色走扩展色（image 模式 = surfaceBright/0.7，纯色 = 面板实底）
    final chrome = theme.extension<AppChromeColors>()!;

    final bar = _buildBarContent(
      context: context,
      theme: theme,
      data: data,
      imageMode: imageMode,
      progressStyle: prefs.barProgressStyle,
    );

    final content = floating
        ? _buildFloatingPlayerBar(
            theme: theme,
            chrome: chrome,
            imageMode: imageMode,
            bar: bar,
          )
        : _buildDockedPlayerBar(
            chrome: chrome,
            imageMode: imageMode,
            bar: bar,
            safeAreaBottom: widget.safeAreaBottom,
          );

    // 未播放时隐藏播放条（不占底部空间）；用 AnimatedSwitcher 做
    // 进入/退出动效（对齐原版 MainLayout.vue 的 PlayerBar 过渡：底部
    // translate-y-full 滑入/滑出，enter 300ms ease-out、leave 反向 ease-in）。
    // 可见条件：有引擎源（source）或有恢复的现场（queue 非空，如「会话记忆」
    // 恢复的暂停会话——source 为 null 但队列/位置已就绪，播放条应显示）。
    return AnimatedSwitcher(
      duration: animDuration(context, const Duration(milliseconds: 300)),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, animation) => SlideTransition(
        // 从自身高度 100% 下方滑入（对齐原版 translate-y-full）；
        // 悬浮层底部定位，滑出即超出窗口底部被裁掉。
        position: Tween<Offset>(
          begin: const Offset(0, 1),
          end: Offset.zero,
        ).animate(animation),
        child: FadeTransition(opacity: animation, child: child),
      ),
      child: data.hasContent
          ? KeyedSubtree(key: const ValueKey('player-bar'), child: content)
          : const SizedBox.shrink(key: ValueKey('player-bar-hidden')),
    );
  }
}
