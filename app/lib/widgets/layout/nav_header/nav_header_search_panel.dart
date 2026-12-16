// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../nav_header.dart';

/// 搜索框宽度：折叠 280 → 聚焦/输入展开 420（有上限，防止缩放下
/// 异常；下拉面板宽度实时跟随搜索框宽度）。
const double _searchCollapsedWidth = 280;
const double _searchExpandedWidth = 420;

/// 面板开合动效时长（比宽度伸展略长，形成「先展开后伸展」的节奏）。
const Duration _panelExpandMs = Duration(milliseconds: 400);
const Duration _panelCollapseMs = Duration(milliseconds: 360);

/// 搜索框宽度伸展动效时长（保持原节奏，不随面板加长）。
const Duration _widthExpandMs = Duration(milliseconds: 180);

/// 顶栏搜索状态与下拉浮层控制（由 [_NavHeaderState] 混入）。
mixin _NavHeaderSearchPanel on ConsumerState<NavHeader>, TickerProvider {
  // ── 搜索：输入 + 下拉 ──────────────────────────────────────
  late final TextEditingController _searchCtrl;
  final _searchFocus = FocusNode();

  /// 搜索框 + 下拉面板的 **TapRegion 组**：两者同组 → 点面板 / 点输入框都算「内部」，
  /// 只有点到组外才收起。
  ///
  /// 修复（2026-10）：旧实现用 `Positioned.fill` 不透明拦截层收起下拉，但该层盖在
  /// **搜索框本身**之上——于是「展开后第二次点击搜索框」被当成点外部 → 输入框失焦收起，
  /// 既不能保持展开状态，也无法点clear/前缀图标或重新定位光标（也被拦截层吞掉）。
  final Object _searchTapGroup = Object();

  /// 搜索下拉锚点：聚焦展开内联面板，点击外部收起（对齐原版 NavSearch
  /// 的搜索历史/热搜/建议交互，但做内联下拉而非弹出式弹窗）。
  final _searchLayerLink = LayerLink();
  OverlayEntry? _searchOverlayEntry;

  /// 搜索框锚点：紧凑/竖屏下搜索框由 Expanded 吃掉剩余宽度（不再按
  /// 280→420 固定宽伸展），下拉面板需实测搜索框真实宽度并同步跟随。
  final GlobalKey _searchFieldKey = GlobalKey();

  /// 当前全屏播放页的路由动画（0 = 折叠，1 = 完全展开；由 `PlayerPage`
  /// 经 [playerRouteAnimationProvider] 写入）。展开开始即收起搜索下拉：浮层挂在
  /// 根 Overlay 上，**不会**随壳内容一起停绘。
  Animation<double>? _playerRouteAnim;

  /// 输入文本 + 宽度动画合并监听（浮层面板内容实时刷新）。
  late final Listenable _searchListenable = Listenable.merge([
    _searchCtrl,
    _widthCtrl,
  ]);

  /// 面板开合动效 + 搜索框宽度动效（宽度与下拉面板同步跟随）。
  late final AnimationController _panelCtrl;
  late final AnimationController _widthCtrl;

  // ── 热搜 / 建议（NT + KG，对齐原版 getHotSearches / getSearchSuggest）──
  Timer? _suggestDebounce;
  String _suggestQuery = '';
  List<HotSearchItem> _hot = const [];
  bool _hotLoading = false;
  List<HotSearchItem> _kugouHot = const [];
  bool _kugouHotLoading = false;
  SuggestData _suggest = const SuggestData();
  bool _suggestLoading = false;

  /// 初始化搜索输入 / 焦点 / 动效控制器（由 [_NavHeaderState.initState] 调用）。
  void _initSearchPanel() {
    // 文本取自 [navSearchQueryProvider]（真值）：页面切换 / 顶栏重建时由
    // provider 回填——否则搜索框会空，而 `/search` 页仍按路由 `?q=` 展示旧
    // 查询的结果（不一致）。
    _searchCtrl = TextEditingController(
      text: ref.read(navSearchQueryProvider) ?? '',
    );
    _searchFocus.addListener(_onSearchFocusChanged);
    _panelCtrl = AnimationController(
      vsync: this,
      duration: _panelExpandMs,
      reverseDuration: _panelCollapseMs,
    );
    // 收起动效结束 → 摘除浮层（见 [_onPanelStatusChanged]）。
    _panelCtrl.addStatusListener(_onPanelStatusChanged);
    _widthCtrl = AnimationController(vsync: this, duration: _widthExpandMs);
  }

  /// 释放搜索相关监听 / 控制器（由 [_NavHeaderState.dispose] 调用）。
  void _disposeSearchPanel() {
    _searchFocus.removeListener(_onSearchFocusChanged);
    _suggestDebounce?.cancel();
    // 浮层必须**同步**摘除，不能等收起动画：顶栏被停绘/收起时 controller
    // 可能随路由变化失活，任何挂在动画完成回调上的移除都不会再执行 → 入口
    // 永久留在根 Overlay：锚点（LayerLink target）消失后 follower 退化为
    // 左上角，旧 State 的 TapRegion 组也已不存在 → 「下拉卡死在左上角且无法解除」。
    _removeSearchOverlay();
    _playerRouteAnim?.removeListener(_onPlayerRouteExpand);
    _playerRouteAnim = null;
    _panelCtrl.removeStatusListener(_onPanelStatusChanged);
    _panelCtrl.dispose();
    _widthCtrl.dispose();
    _searchCtrl.dispose();
    _searchFocus.dispose();
  }

  double get _searchWidth =>
      _searchCollapsedWidth +
      (_searchExpandedWidth - _searchCollapsedWidth) * _widthCtrl.value;

  /// 搜索框聚焦 → 展开下拉；失焦 → 收起。
  void _onSearchFocusChanged() {
    if (_searchFocus.hasFocus) {
      _showSearchDropdown();
    } else {
      _hideSearchDropdown();
    }
  }

  void _showSearchDropdown() {
    if (_searchOverlayEntry != null) {
      _panelCtrl.forward();
      _widthCtrl.forward();
      return;
    }
    final overlay = Overlay.of(context);
    final entry = OverlayEntry(builder: (_) => _buildSearchOverlay());
    _searchOverlayEntry = entry;
    overlay.insert(entry);
    _panelCtrl.forward(from: 0);
    _widthCtrl.forward();
    _loadHot();
  }

  void _hideSearchDropdown() {
    _suggestDebounce?.cancel();
    _widthCtrl.reverse();
    if (_searchOverlayEntry == null) return;
    // 收起动效期间浮层仍挂在 Overlay 上（保持原节奏），动效走到 dismissed 后
    // 由 [_onPanelStatusChanged] 摘除；已在收起态（值为 0、状态不再变化）时
    // 状态监听不会触发，直接摘。
    _panelCtrl.reverse();
    if (_panelCtrl.isDismissed) _removeSearchOverlay();
  }

  /// 面板收起动画走完 → 摘除浮层。
  ///
  /// 刻意**不用** `_panelCtrl.reverse().whenComplete(...)`：`TickerFuture` 在
  /// ticker 被取消（快速重开时下一次 `forward`、或 controller 被 dispose）
  /// 时**永不完成**，回调不跑 → 入口永久残留在根 Overlay（也不再有 State 能
  /// 摘除它）。状态监听对这两种取消都免疫，且不会像「每次 forward 都先摘再插」
  /// 那样产生重复入口。
  void _onPanelStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.dismissed) _removeSearchOverlay();
  }

  void _removeSearchOverlay() {
    final entry = _searchOverlayEntry;
    _searchOverlayEntry = null;
    // 不判 `entry.mounted`：插入后若同一帧就被卸载，入口还没有对应的
    // `_OverlayEntryWidget`（mounted 为 false）但**已登记**在 Overlay 里，
    // 跳过 remove 会留下孤儿入口（正是本 bug 的残留形态）。字段置空保证
    // 只会调用一次，不会触发 remove 的重复断言。
    entry?.remove();
  }

  /// 绑定/解绑播放页路由动画（幂等）。
  void _bindPlayerRouteAnim(Animation<double>? next) {
    if (identical(_playerRouteAnim, next)) return;
    _playerRouteAnim?.removeListener(_onPlayerRouteExpand);
    _playerRouteAnim = next;
    next?.addListener(_onPlayerRouteExpand);
    _onPlayerRouteExpand();
  }

  /// 播放页开始展开（壳内容随后整体停绘）→ 收起搜索下拉。
  ///
  /// 下拉浮层在**根 Overlay** 里（见 [_buildSearchOverlay]），不在壳子树内，
  /// 因此不会随壳内容停绘。这里必须**同步**摘除：壳内容停绘时 `TickerMode`
  /// 会暂停本 State 的动画，面板的收起反转可能永远走不到 `dismissed`，
  /// 浮层会永久悬在播放页左上角。
  void _onPlayerRouteExpand() {
    final anim = _playerRouteAnim;
    if (anim == null ||
        anim.status != AnimationStatus.forward ||
        anim.value <= 0) {
      return;
    }
    if (_searchFocus.hasFocus) {
      _searchFocus.unfocus(); // → [_onSearchFocusChanged] → 收起
    } else {
      _hideSearchDropdown();
    }
    // 不等收起动画：见上方注释。
    _removeSearchOverlay();
  }

  /// 下拉浮层：只放**锚定面板**（外部点击收起改由 [TapRegion] 按组判定，见 [_searchTapGroup]）。
  ///
  /// 不再使用全屏拦截层：那样会「吞掉」第一次外部点击（点一下只收起、不生效），
  /// 且盖住搜索框本身（本 bug 的成因）。
  Widget _buildSearchOverlay() {
    return TapRegion(
      // 与搜索框同组：点面板内部不收起
      groupId: _searchTapGroup,
      child: Stack(
        children: [
          CompositedTransformFollower(
            link: _searchLayerLink,
            // 面板顶边（followerAnchor topLeft）对齐搜索框底边
            // （targetAnchor bottomLeft）——Noctalia 式「嵌入」：面板紧贴
            // 搜索框下方、顶边圆角归零，视觉一体无间隙
            targetAnchor: Alignment.bottomLeft,
            followerAnchor: Alignment.topLeft,
            offset: Offset.zero,
            child: ListenableBuilder(
              listenable: _searchListenable,
              builder: (_, _) {
                final media = MediaQuery.of(context);
                final compact = isNarrowContentWidth(media.size.width);
                final double panelWidth;
                if (compact) {
                  // 竖屏/紧凑：宽度与实测搜索框一致（左对齐内嵌），窗口缩放
                  // 时随 MediaQuery 重建；未测到尺寸时按剩余宽度兜底。
                  final ro = _searchFieldKey.currentContext?.findRenderObject();
                  final measured = ro is RenderBox && ro.hasSize
                      ? ro.size.width
                      : null;
                  panelWidth = (measured ?? (media.size.width - 140))
                      .clamp(
                        140.0,
                        (media.size.width - 24).clamp(140.0, double.infinity),
                      )
                      .toDouble();
                } else {
                  panelWidth = _searchWidth
                      .clamp(
                        0.0,
                        (media.size.width - 76).clamp(160.0, double.infinity),
                      )
                      .toDouble();
                }
                return _SearchDropdown(
                  width: panelWidth,
                  query: _searchCtrl.text.trim(),
                  panelCtrl: _panelCtrl,
                  hot: _hot,
                  hotLoading: _hotLoading,
                  kugouHot: _kugouHot,
                  kugouHotLoading: _kugouHotLoading,
                  suggest: _suggest,
                  suggestLoading: _suggestLoading,
                  onSearch: _submitSearch,
                  onRemove: (word) => ref
                      .read(appPrefsProvider.notifier)
                      .removeSearchHistory(word),
                  onClear: () =>
                      ref.read(appPrefsProvider.notifier).clearSearchHistory(),
                  onPickSong: _playSuggestSong,
                  onPickAlbum: _openSuggestAlbum,
                  onPickArtist: _openSuggestArtist,
                  onPickPlaylist: _openSuggestPlaylist,
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  /// 搜索框输入变化：空 → 热搜；非空 → 300ms debounce 拉建议。
  void _onSearchChanged(String text) {
    // 文本先写回 provider（真值）：跨页面保留，且与搜索页展示的查询一致。
    ref.read(navSearchQueryProvider.notifier).set(text);
    _suggestDebounce?.cancel();
    final query = text.trim();
    if (query.isEmpty) {
      setState(() {
        _suggest = const SuggestData();
        _suggestLoading = false;
      });
      _loadHot();
    } else {
      _suggestDebounce = Timer(
        const Duration(milliseconds: 300),
        () => _loadSuggest(query),
      );
    }
  }

  Future<void> _loadHot() async {
    // 双平台热搜并行：NT + KG，各自失败静默（对齐原版 console.warn）
    final futures = <Future<void>>[];
    if (_hot.isEmpty && !_hotLoading) {
      futures.add(_fetchNeteaseHot());
    }
    if (_kugouHot.isEmpty && !_kugouHotLoading) {
      futures.add(_fetchKugouHot());
    }
    await Future.wait(futures);
  }

  Future<void> _fetchNeteaseHot() async {
    if (_hotLoading) return;
    setState(() => _hotLoading = true);
    try {
      final items = await ref.read(neteaseApiProvider).searchHot();
      if (!mounted) return;
      setState(() {
        _hot = items;
        _hotLoading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _hotLoading = false);
    }
  }

  Future<void> _fetchKugouHot() async {
    if (_kugouHotLoading) return;
    setState(() => _kugouHotLoading = true);
    try {
      final items = await ref.read(kugouApiProvider).searchHot();
      if (!mounted) return;
      setState(() {
        _kugouHot = items;
        _kugouHotLoading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _kugouHotLoading = false);
    }
  }

  Future<void> _loadSuggest(String query) async {
    final word = query.trim();
    if (word.isEmpty) return;
    setState(() {
      _suggestQuery = word;
      _suggestLoading = true;
    });
    // 双平台建议并行；单平台失败不影响另一平台
    final results = await Future.wait<SuggestData>([
      _safeSuggest(() => ref.read(neteaseApiProvider).searchSuggest(word)),
      _safeSuggest(() => ref.read(kugouApiProvider).searchSuggest(word)),
    ]);
    if (!mounted || _suggestQuery != word) return; // 过期响应丢弃
    final ne = results[0];
    final kg = results[1];
    setState(() {
      // KG 建议条目 source=='kugou'，合并进同一分类列表（行内带平台角标）
      _suggest = SuggestData(
        songs: [...ne.songs, ...kg.songs],
        albums: [...ne.albums, ...kg.albums],
        artists: ne.artists,
        playlists: ne.playlists,
      );
      _suggestLoading = false;
    });
  }

  /// 包装建议请求：失败返回空 [SuggestData]（单平台失败不阻塞合并）。
  Future<SuggestData> _safeSuggest(Future<SuggestData> Function() fetch) async {
    try {
      return await fetch();
    } catch (_) {
      return const SuggestData();
    }
  }

  void _submitSearch(String q) {
    final query = q.trim();
    if (query.isEmpty) return;
    // 对齐原版 data store：提交即记录搜索历史
    ref.read(appPrefsProvider.notifier).addSearchHistory(query);
    context.go('/search?q=${Uri.encodeQueryComponent(query)}');
    _searchFocus.unfocus();
  }

  // ── 建议点击（对齐原版 navigateToResource）──────────────

  /// 建议歌曲：解析播放 URL → 完整转码播放。
  ///
  /// 建议条目本身只有标题/歌手（无封面），播放前先补齐完整 Track：
  /// - NT：song_detail 批量取详情（含封面/歌手/专辑），失败回退轻量构造；
  /// - KG：建议只有 songid，按歌名搜索取 hash + 封面（[suggestSongToTrack]）。
  Future<void> _playSuggestSong(SuggestSongItem song) async {
    // 建议条目按来源经注册表解析为完整曲目 + 直链（NT 取详情 / KG 取 hash）。
    final resolved = await sourcePlatform(song.source)
        .resolveSuggestSong(ref, song);
    if (!mounted) return;
    final url = resolved?.url;
    if (resolved == null || url == null || url.isEmpty) {
      toast(context.l10n.trackListNoPlayableSource);
      return;
    }
    unawaited(
      ref
          .read(playbackProvider.notifier)
          .playNow(resolved.track, resolvedUrl: url),
    );
    _searchFocus.unfocus();
  }

  /// 建议专辑：按来源分发专辑详情弹窗（NT / KG 各自专辑接口，
  /// albumid 不能跨平台混用，对齐搜索页 `_onCoverTap` 的平台分发）。
  void _openSuggestAlbum(SuggestSimpleItem album) {
    _searchFocus.unfocus();
    final cover = CoverItem(
      id: album.id,
      title: album.name,
      source: album.source,
    );
    // 按来源经注册表分发专辑详情（不再硬编码 KG / NT 分支）。
    sourcePlatform(album.source)
        .openCover(context, ref, SourceSearchKind.album, cover);
  }

  /// 建议歌手：NT 歌手热门歌曲弹窗。
  void _openSuggestArtist(SuggestSimpleItem artist) {
    _searchFocus.unfocus();
    showNeteaseArtistDialog(
      context,
      CoverItem(id: artist.id, title: artist.name),
    );
  }

  /// 建议歌单：NT 歌单详情弹窗。
  void _openSuggestPlaylist(SuggestSimpleItem playlist) {
    _searchFocus.unfocus();
    showPlaylistDetailDialog(
      context,
      CoverItem(id: playlist.id, title: playlist.name),
    );
  }
}
