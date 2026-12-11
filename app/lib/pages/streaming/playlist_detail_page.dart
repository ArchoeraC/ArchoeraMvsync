// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../services/netease/track.dart';
import '../../services/streaming/streaming_client.dart';
import '../../services/streaming/streaming_provider.dart';
import 'detail_state.dart';

part 'playlist_detail/playlist_detail_page_view.dart';

/// 流媒体歌单详情页。
///
/// 页面只在 `_PlaylistDetailView` 里声明：拉歌曲、头部元信息、歌曲列表主体；
/// 加载 / 错误状态迁移与播放、右键菜单接线由 [StreamingDetailStateMixin]
/// 统一提供。
class StreamingPlaylistDetailPage extends ConsumerStatefulWidget {
  const StreamingPlaylistDetailPage({super.key, required this.id});

  final String id;

  @override
  ConsumerState<StreamingPlaylistDetailPage> createState() =>
      _StreamingPlaylistDetailPageState();
}

class _StreamingPlaylistDetailPageState
    extends ConsumerState<StreamingPlaylistDetailPage>
    with
        StreamingDetailStateMixin<StreamingPlaylistDetailPage, List<Track>>,
        _PlaylistDetailView {
  @override
  Widget build(BuildContext context) => buildStreamingDetailPage(context);
}
