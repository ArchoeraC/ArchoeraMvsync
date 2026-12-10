// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../l10n/l10n.dart';
import '../../services/netease/netease_api.dart';
import '../../services/netease/track.dart';
import '../../services/streaming/streaming_client.dart';
import '../../services/streaming/streaming_models.dart';
import '../../services/streaming/streaming_provider.dart';
import '../../widgets/common/smooth_wheel_scroll_controller.dart';
import '../../widgets/list/cover_grid.dart';
import 'detail_scaffold.dart';
import 'detail_state.dart';

part 'artist_detail/artist_detail_page_view.dart';

/// 歌手页载荷：专辑网格 + 全部歌曲（一次加载、一起呈现）。
typedef _ArtistDetailData = ({List<StreamingAlbum> albums, List<Track> songs});

/// 流媒体歌手详情页：专辑网格 + 全部歌曲。
///
/// 页面只在 `_ArtistDetailView` 里声明：拉专辑与歌曲、头部元信息、双段主体；
/// 加载 / 错误状态迁移与播放、右键菜单接线由 [StreamingDetailStateMixin]
/// 统一提供。专辑网格与页面级弹簧滚动控制器是歌手页特化，留在本页。
class StreamingArtistDetailPage extends ConsumerStatefulWidget {
  const StreamingArtistDetailPage({super.key, required this.id});

  final String id;

  @override
  ConsumerState<StreamingArtistDetailPage> createState() =>
      _StreamingArtistDetailPageState();
}

class _StreamingArtistDetailPageState
    extends ConsumerState<StreamingArtistDetailPage>
    with
        StreamingDetailStateMixin<StreamingArtistDetailPage, _ArtistDetailData>,
        _ArtistDetailView {
  @override
  Widget build(BuildContext context) => buildStreamingDetailPage(context);
}
