// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// ignore_for_file: invalid_use_of_protected_member

part of '../player_page.dart';

/// `_buildPage` 的拆分实现：整页骨架 → 背景层 → 布局层 → 顶栏 / 主体 / 底栏。
///
/// 所有片段共享 [_PlayerPageViewData]（单次 build 内的一次性 `ref.watch`），
/// 保证 widget 树顺序、Key 与动画参数与拆分前一致。
extension _PlayerPageView on _PlayerPageState {
  Widget _buildPage(BuildContext context) {
    final data = _readViewData(context);
    // 播放页常驻不透明底色：任何背景层尚未绘制时也保证整页不透明，
    // 避免透出下方壳层。背景本身从进入动画第一帧就挂载（见下方
    // PlayerBackground 的 active 参数），不再留出发黑的空档。
    final playerBg =
        data.theme.extension<AppChromeColors>()?.playerBackground ??
        data.colorScheme.surface;
    return Scaffold(
      backgroundColor: playerBg,
      // 硬裁切到播放页范围（对齐原版 FullPlayer 根节点 `overflow-hidden`）：
      // 封面背景经 blur/scale 后的绘制不会溢出到播放页之外。
      // 收起动画期间冻结页内所有 ticker（歌词墙 / 封面脉冲 / 频谱等），只保留
      // 路由自身的下滑；对齐 SPlayer-Next 在 `before-leave` 里 `lyric.freeze()`
      // + 停表，把帧预算让给壳层恢复布局，避免收起时卡顿。
      body: _buildBody(context, data, playerBg),
    );
  }

  /// 收集本帧需要的播放状态与偏好（顺序与原 `_buildPage` 的 watch 一致）。
  _PlayerPageViewData _readViewData(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final l10n = context.l10n;
    final notifier = ref.read(playbackProvider.notifier);
    final hasSource = ref.watch(
      playbackProvider.select((s) => s.source != null),
    );
    final source = ref.watch(playbackProvider.select((s) => s.source));
    final current = ref.watch(playbackProvider.select((s) => s.track));
    final title = ref.watch(playbackProvider.select((s) => s.title)) ?? '';
    final subtitle =
        ref.watch(playbackProvider.select((s) => s.subtitle)) ?? '';
    final quality = ref.watch(playbackProvider.select((s) => s.quality));
    // 可选档位（KG hash 等差异由 _availableLevels 封装）。
    final qualityLevels = _availableLevels(current);
    final buffering = ref.watch(playbackProvider.select((s) => s.buffering));
    final playing = ref.watch(playbackProvider.select((s) => s.playing));
    final shuffle = ref.watch(playbackProvider.select((s) => s.shuffle));
    final repeatMode = ref.watch(playbackProvider.select((s) => s.repeatMode));
    final hasQueue = ref.watch(playbackProvider.select((s) => s.hasQueue));
    final hasContent = hasSource || hasQueue;
    final canLike = current != null && sourceSupportsLike(current.source);
    final canComment = current != null && sourceSupportsComment(current.source);
    final liked = canLike
        ? ref.watch(likeControllerProvider).isLiked(current)
        : false;

    final prefs = ref.watch(appPrefsProvider);
    final showLyrics = prefs.showLyricsInPlayer;
    final transitionStyle = prefs.transitionStyle;
    final layout = playerLayoutFor(prefs.coverLayout);
    final coverLyricRatio = prefs.coverLyricRatio;
    final autoCenterCover = prefs.autoCenterCover;
    final autoImmersive = prefs.autoImmersive;
    // 整幅封面布局需要页面级封面面板宽度（其余布局为 0）。
    final pageSize = MediaQuery.sizeOf(context);
    final fullscreenCoverWidth = layout is PosterPlayerLayout
        ? (pageSize.width * PosterPlayerLayout.coverWidthFraction).clamp(
            0.0,
            (pageSize.width - PosterPlayerLayout.lyricsMinWidth).clamp(
              0.0,
              pageSize.width,
            ),
          )
        : 0.0;
    final coverKey = current != null
        ? '${current.source}/${current.id}'
        : 'local:$source';
    // 重内容（歌词块、背景的水纹/流体层）等路由进入动画结束后再挂载；性能
    // 模式直切视为已完成。背景的轻量预览层不在此门控内。
    final contentMounted =
        _contentMounted ||
        (MediaQuery.maybeDisableAnimationsOf(context) ?? false);
    // 用 valueOrNull 保留上一份歌词：即使 provider 因（歌词相关）偏好变化重算
    // 而短暂 loading，也不闪「暂无歌词」。
    final hasLyrics =
        (ref.watch(currentLyricsProvider).value ?? const <LyricGroup>[])
            .isNotEmpty;
    final chromeOpacity = (!autoImmersive || _controlsVisible) ? 1.0 : 0.0;
    return _PlayerPageViewData(
      theme: theme,
      colorScheme: colorScheme,
      l10n: l10n,
      notifier: notifier,
      hasSource: hasSource,
      current: current,
      title: title,
      subtitle: subtitle,
      quality: quality,
      qualityLevels: qualityLevels,
      buffering: buffering,
      playing: playing,
      shuffle: shuffle,
      repeatMode: repeatMode,
      hasQueue: hasQueue,
      hasContent: hasContent,
      canLike: canLike,
      canComment: canComment,
      liked: liked,
      prefs: prefs,
      layout: layout,
      showLyrics: showLyrics,
      transitionStyle: transitionStyle,
      coverLyricRatio: coverLyricRatio,
      autoCenterCover: autoCenterCover,
      autoImmersive: autoImmersive,
      pageSize: pageSize,
      fullscreenCoverWidth: fullscreenCoverWidth,
      coverKey: coverKey,
      contentMounted: contentMounted,
      hasLyrics: hasLyrics,
      chromeOpacity: chromeOpacity,
    );
  }

  Widget _buildBody(
    BuildContext context,
    _PlayerPageViewData data,
    Color playerBg,
  ) {
    final autoImmersive = data.autoImmersive;
    return TickerMode(
      enabled: !_closing,
      child: MouseRegion(
        onEnter: (_) {
          if (!mounted) return;
          if (!_pointerInside) setState(() => _pointerInside = true);
          _pokeControls();
        },
        onExit: (_) {
          if (!mounted) return;
          setState(() => _pointerInside = false);
          // 自动沉浸：指针离开窗口立即隐藏控件（含顶栏）。
          if (ref.read(appPrefsProvider).autoImmersive) {
            _hideTimer?.cancel();
            setState(() => _controlsVisible = false);
          }
        },
        cursor: (autoImmersive && !_controlsVisible)
            ? SystemMouseCursors.none
            : MouseCursor.defer,
        child: ClipRect(
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerHover: (_) => _pokeControls(),
            onPointerDown: (_) => _pokeControls(),
            onPointerSignal: (_) => _pokeControls(),
            child: Stack(
              children: [
                Positioned.fill(child: ColoredBox(color: playerBg)),
                _buildBackground(data),
                const Positioned.fill(child: PlayerScrimOverlay()),
                _buildLayoutLayer(context, data),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 背景层（常驻，独立重绘）。
  Widget _buildBackground(_PlayerPageViewData data) {
    return Positioned.fill(
      // 背景独立成层：歌词/频谱/进度持续重绘时，背景（已烘焙的
      // 静态贴图 + 压暗）不再随父层重放光栅化；Skia 后端可将其
      // 缓存为纹理复用（对齐 runtime-resource-optimization §4）。
      //
      // 进入动画期间即挂载：轻量样式（渐变 / 纯色 / 模糊 / 主色）
      // 直接出最终画面；水纹 / 流体等重效果先由模糊封面预览铺底，
      // 等路由动画结束（contentMounted）再挂载并淡入，避免黑屏。
      child: RepaintBoundary(
        child: PlayerBackground(
          cover: data.current?.cover,
          playing: data.playing,
          active: data.contentMounted,
          paused: _closing,
          hasLyric: data.hasLyrics,
        ),
      ),
    );
  }

  /// 布局层：页面级视觉（整幅封面等）+ 遮罩 + 顶栏 / 主体 / 底栏。
  Widget _buildLayoutLayer(BuildContext context, _PlayerPageViewData data) {
    final layoutCtx = _buildLayoutContext(context, data);
    final backdrop = data.layout.buildBackdrop(context, layoutCtx);
    final scrims = data.layout.buildScrims(context, layoutCtx);
    // 布局层：封面 / 曲目信息 / 歌词由新布局的 live 元素从旧
    // 矩形变换到自身矩形，其余 chrome 交叉淡化。背景层保持常驻。
    return Positioned.fill(
      child: PlayerLayoutSwitcher(
        layoutId: data.layout.id,
        keysForLayout: _keysForLayout,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 布局自己的页面级视觉（整幅封面等）。
            if (backdrop != null)
              Positioned.fill(child: IgnorePointer(child: backdrop)),
            // 布局自己的遮罩（自动沉浸时随 chrome 一起淡出）。
            if (scrims != null) _buildScrims(context, data, scrims),
            _buildChromeColumn(context, data, layoutCtx),
          ],
        ),
      ),
    );
  }

  /// 声明式解析频谱落点：偏好开关 → 频谱样式注册表的 host 声明 →
  /// 布局注册表的 supportsCoverSpectrum 能力；页面不判断具体样式 id。
  PlayerSpectrumPlacement _spectrumPlacement(AppPrefs p, PlayerLayout layout) {
    if (!p.enableSpectrum || p.performanceMode) {
      return PlayerSpectrumPlacement.none;
    }
    final host = spectrumStyleRendererFor(p.spectrumStyle).host;
    if (host == SpectrumHost.band) return PlayerSpectrumPlacement.band;
    return layout.supportsCoverSpectrum
        ? PlayerSpectrumPlacement.cover
        : PlayerSpectrumPlacement.none;
  }

  PlayerLayoutContext _buildLayoutContext(
    BuildContext context,
    _PlayerPageViewData data,
  ) {
    return PlayerLayoutContext(
      current: data.current,
      coverKey: data.coverKey,
      title: data.title,
      subtitle: data.subtitle,
      playing: data.playing,
      hasContent: data.hasContent,
      hasLyrics: data.hasLyrics,
      showLyrics: data.showLyrics,
      contentMounted: data.contentMounted,
      transitionStyle: data.transitionStyle,
      coverLyricRatio: data.coverLyricRatio,
      autoCenterCover: data.autoCenterCover,
      slideNext: _slideNext,
      coverPulse: _coverPulse,
      beatStrength: _lastBeatStrength,
      pageWidth: data.pageSize.width,
      pageHeight: data.pageSize.height,
      fullscreenCoverWidth: data.fullscreenCoverWidth,
      chromeOpacity: data.chromeOpacity,
      buffering: data.buffering,
      hasSource: data.hasSource,
      onDragChanged: (v) {
        _onSeekDragStart(v);
        setState(() => _dragMs = v);
      },
      onSeekEnd: (v) {
        _onSeekDragEnd(v);
        setState(() => _dragMs = null);
      },
      l10n: data.l10n,
      onSeekLyric: data.hasSource
          ? (ms) => data.notifier.seek(Duration(milliseconds: ms))
          : null,
      dragMs: _dragMs,
      sharedKeys: _keysForLayout(data.layout.id),
      spectrumPlacement: _spectrumPlacement(data.prefs, data.layout),
    );
  }

  Widget _buildScrims(
    BuildContext context,
    _PlayerPageViewData data,
    Widget scrims,
  ) {
    return Positioned.fill(
      child: IgnorePointer(
        child: AnimatedOpacity(
          opacity: data.chromeOpacity,
          duration: animDuration(context, const Duration(milliseconds: 300)),
          curve: Curves.easeOut,
          child: scrims,
        ),
      ),
    );
  }

  Widget _buildChromeColumn(
    BuildContext context,
    _PlayerPageViewData data,
    PlayerLayoutContext layoutCtx,
  ) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: kPlayerPageHorizontalPadding,
        ),
        child: Column(
          children: [
            // 自动沉浸：控件隐藏时顶栏一并淡出（普通模式顶栏常驻）。
            _buildTopBar(context, data),
            Expanded(child: data.layout.buildBody(context, layoutCtx)),
            if (data.layout.usesDefaultBottomBar)
              _buildBottomOverlay(context, data),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar(BuildContext context, _PlayerPageViewData data) {
    final autoImmersive = data.autoImmersive;
    final hasLyrics = data.hasLyrics;
    final showLyrics = data.showLyrics;
    final layout = data.layout;
    return AnimatedOpacity(
      opacity: (!autoImmersive || _controlsVisible) ? 1 : 0,
      duration: animDuration(context, const Duration(milliseconds: 300)),
      curve: Curves.easeOut,
      child: IgnorePointer(
        ignoring: autoImmersive && !_controlsVisible,
        child: _PlayerTopBar(
          l10n: data.l10n,
          showLyrics: showLyrics,
          hasLyrics: hasLyrics,
          colorScheme: data.colorScheme,
          current: data.current,
          quality: data.quality,
          qualityLevels: data.qualityLevels,
          isFullScreen: _isFullScreen,
          layoutId: layout.id,
          // 统一走收起入口（幂等）：连点关闭时
          // 第二次 pop 会落到下层页面，把用户踢出
          // 当前页面。
          onClose: closePlayerPage,
          onSelectLayout: (id) =>
              ref.read(appPrefsProvider.notifier).setCoverLayout(layout: id),
          onToggleLyrics: hasLyrics && layout.lyricsToggleable
              ? () => ref
                    .read(appPrefsProvider.notifier)
                    .setShowLyricsInPlayer(!showLyrics)
              : null,
          onSelectQuality: data.notifier.setQuality,
          onToggleFullscreen: _toggleFullscreen,
          borderless: data.prefs.windowDecor == WindowDecor.borderless,
        ),
      ),
    );
  }

  Widget _buildBottomOverlay(BuildContext context, _PlayerPageViewData data) {
    final current = data.current;
    return _PlayerBottomOverlay(
      controlsVisible: _controlsVisible,
      theme: data.theme,
      dragMs: _dragMs,
      buffering: data.buffering,
      hasSource: data.hasSource,
      hasContent: data.hasContent,
      hasQueue: data.hasQueue,
      canLike: data.canLike,
      canComment: data.canComment,
      liked: data.liked,
      current: current,
      shuffle: data.shuffle,
      repeatMode: data.repeatMode,
      playing: data.playing,
      showProgressLyric: data.prefs.showProgressLyric,
      showSpectrum:
          _spectrumPlacement(data.prefs, data.layout) ==
          PlayerSpectrumPlacement.band,
      onDragChanged: (v) {
        _onSeekDragStart(0);
        setState(() => _dragMs = v);
      },
      onSeekEnd: (v) {
        _onSeekDragEnd(0);
        setState(() => _dragMs = null);
      },
      onToggleLike: _toggleLike,
      onShowComments: () {
        if (current != null) {
          showCommentDialog(context, track: current);
        }
      },
    );
  }
}
