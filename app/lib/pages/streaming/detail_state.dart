// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 流媒体详情页（专辑 / 歌手 / 歌单）共享的声明式状态与组装。
///
/// 三个页面原先各自复制 `_songs / _error / _loading` + setState 样板、
/// `_playSongFromList / _showSongMenu` 接线以及 DetailScaffold 头部拼装。
/// 这里把这些**行为**收进一个 mixin：页面只声明「拉什么（[loadDetailData]）、
/// 头部是什么（[detailHeading]）、曲目有哪些（[detailSongs]）、主体怎么画
/// （[buildDetailBody]）」，骨架负责状态迁移、播放全部 / 起播 / 右键菜单与
/// 加载骨架的排版。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../services/netease/track.dart';
import '../../services/playback/playback_notifier.dart';
import '../../services/streaming/streaming_client.dart';
import '../../services/streaming/streaming_provider.dart';
import '../../widgets/dialogs/track_context_menu.dart';
import '../../widgets/list/song_list.dart';
import 'detail_scaffold.dart';

/// 详情页头部声明值：页面只给数据，排版交给 [DetailHeader]。
class StreamingDetailHeading {
  const StreamingDetailHeading({
    required this.title,
    this.cover,
    this.circle = false,
    this.subtitle = '',
  });

  final String? cover;
  final bool circle;
  final String title;
  final String subtitle;
}

/// 详情页共享状态机 + 声明式组装。
///
/// [W] 为页面 Widget，[D] 为本页加载载荷（专辑 / 歌单为 `List<Track>`，
/// 歌手页为「专辑网格 + 全部歌曲」的记录）。页面按下列顺序 compose：
///
/// ```dart
/// class _State extends ConsumerState<Page>
///     with StreamingDetailStateMixin<Page, List<Track>>, _PageView {}
/// ```
///
/// 页面在 `build` 中直接返回 [buildStreamingDetailPage]；[initState] 由本
/// mixin 接管并自动发起首载，页面无需再写 `initState / _load`。
mixin StreamingDetailStateMixin<W extends ConsumerStatefulWidget, D>
    on ConsumerState<W> {
  D? _data;
  String? _error;
  bool _loading = true;

  // ── 页面声明（每页只写这几处）────────────────────────────────

  /// 用已解析凭据的 [client] 拉取本页载荷（失败直接抛，由 mixin 统一转错误态）。
  Future<D> loadDetailData(StreamingClient client);

  /// 本页曲目：用于「播放全部」与列表高亮；无曲目的页面返回 null。
  List<Track>? get detailSongs;

  /// 头部数据。getter 在 build 期间求值，可安全 `ref.watch` 元信息。
  StreamingDetailHeading get detailHeading;

  /// 加载成功后的主体（此时 [data] 一定非空）。播放高亮由 mixin 传入。
  Widget buildDetailBody(
    BuildContext context,
    D data, {
    required String? playingId,
    required bool isPlaying,
  });

  // ── 状态迁移（统一入口，页面不再写 setState 样板）──────────────

  /// 已加载载荷（未加载时为 null）。
  D? get detailData => _data;

  /// 加载错误描述（`no-server` 表示未配置 / 未激活服务器）。
  String? get detailError => _error;

  /// 是否正在加载。
  bool get detailLoading => _loading;

  /// 进入加载态：清空上次错误（保留旧载荷，重试成功前不闪空态）。
  void startDetailLoading() {
    setState(() {
      _loading = true;
      _error = null;
    });
  }

  /// 加载成功：写入载荷并退出加载态。
  void setDetailLoaded(D data) {
    setState(() {
      _data = data;
      _loading = false;
    });
  }

  /// 加载失败：记录错误并退出加载态（旧载荷保留，与原实现一致）。
  void setDetailError(String error) {
    setState(() {
      _error = error;
      _loading = false;
    });
  }

  /// 解析激活服务器凭据并发起加载；无服务器 → `no-server`，异常 → 错误态。
  Future<void> loadDetail() async {
    startDetailLoading();
    final id = ref.read(streamingProvider).activeServerId;
    // 凭据按需解密：解析带凭据配置并发起请求（不读状态明文）。
    final cfg = id == null
        ? null
        : await ref.read(streamingProvider.notifier).resolvedServer(id);
    if (!mounted) return;
    if (cfg == null) {
      setDetailError('no-server');
      return;
    }
    try {
      final data = await loadDetailData(StreamingClient(cfg));
      if (!mounted) return;
      setDetailLoaded(data);
    } catch (e) {
      if (!mounted) return;
      setDetailError('$e');
    }
  }

  @override
  void initState() {
    super.initState();
    loadDetail();
  }

  // ── 播放 / 右键菜单接线（三页同一套语义）──────────────────────

  /// 列表内起播：以被点曲目在 [songs] 中的位置为起点播放整个队列。
  void playFromDetailList(List<Track> songs, Track track) {
    final idx = songs.indexWhere((x) => x.id == track.id);
    ref
        .read(playbackProvider.notifier)
        .playQueue(songs, startIndex: idx < 0 ? 0 : idx);
  }

  /// 「播放全部」：以当前页曲目整列入队。
  void playAllDetailSongs() {
    final songs = detailSongs;
    if (songs == null || songs.isEmpty) return;
    ref.read(playbackProvider.notifier).playQueue(songs);
  }

  /// 曲目右键菜单（播放项复用 [playFromDetailList]）。
  void showDetailSongMenu(List<Track> songs, Track track, Offset position) {
    showTrackContextMenu(
      context,
      ref: ref,
      track: track,
      position: position,
      onPlay: () => playFromDetailList(songs, track),
    );
  }

  // ── 声明式组装 ─────────────────────────────────────────────

  /// 详情页骨架：返回栏 + 头部（含播放全部）+ 加载 / 错误 / 主体。
  Widget buildStreamingDetailPage(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    // 只订阅行高亮需要的低频字段：引擎位置 / FFT 高频更新不触发整页重建。
    final playback = ref.watch(
      playbackProvider.select((s) => (trackId: s.trackId, playing: s.playing)),
    );
    final heading = detailHeading;
    final data = detailData;
    final songs = detailSongs;

    return DetailScaffold(
      header: DetailHeader(
        cover: heading.cover,
        circle: heading.circle,
        title: heading.title,
        subtitle: heading.subtitle,
        onPlayAll: songs == null || songs.isEmpty ? null : playAllDetailSongs,
      ),
      body: DetailBody(
        loading: detailLoading,
        error: detailError,
        l10n: l10n,
        scheme: scheme,
        onRetry: loadDetail,
        child: data == null
            ? const SizedBox.shrink()
            : buildDetailBody(
                context,
                data,
                playingId: playback.trackId,
                isPlaying: playback.playing,
              ),
      ),
    );
  }

  /// 统一歌曲列表：专辑 / 歌单 / 歌手页共用高亮与右键菜单接线。
  Widget detailSongList(
    List<Track> songs, {
    Key? key,
    required String? playingId,
    required bool isPlaying,
  }) {
    return SongList(
      key: key,
      items: songs,
      playingId: playingId,
      isPlaying: isPlaying,
      showAlbum: true,
      onPlay: (t) => playFromDetailList(songs, t),
      onContextMenu: (t, pos) => showDetailSongMenu(songs, t, pos),
    );
  }
}
