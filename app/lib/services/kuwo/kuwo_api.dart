// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// KW API 封装（Dart 直连，对齐 apis/kuwo 的协议层）。
///
/// 与 KG / QM 同构的分层：协议（`apis/kuwo`，纯函数 + 原始条目）→ 本门面
/// （归一为 [Track] / [CoverItem] + 播放降级）→ 音源注册表
/// （`services/source/platforms/kuwo_source.dart`）。
///
/// 关键事实（实测，详见各 mixin 注释）：
/// - 长链参数（登录 / 取流）走 `Base64(DES_ECB(明文, key[:8]))`；
/// - 取流查询串必须带 `type` / `br` / `rid`，缺 `type` 直接 404、缺 `br`/`rid`
///   回 4011 parameter error；
/// - 免登录链路会把高码率降级成占位流，**码率 / rid 与请求不符一律判无效**；
/// - 歌词是 `yeelion` XOR + zlib + GBK，与通用歌词管线不共用解码。
library;

import 'package:flutter/foundation.dart';

import '../../apis/kuwo/core/cloud_sync.dart';
import '../../apis/kuwo/core/config.dart';
import '../../apis/kuwo/core/lyric.dart';
import '../../apis/kuwo/core/parse.dart';
import '../../apis/kuwo/core/request.dart';
import '../../apis/kuwo/core/session.dart';
import '../../apis/kuwo/modules/library.dart';
import '../../apis/kuwo/modules/login.dart';
import '../../apis/kuwo/modules/lyric.dart';
import '../../apis/kuwo/modules/search.dart';
import '../../apis/kuwo/modules/song_url.dart';
import '../../apis/lyric/types.dart' show LyricMatchResult;
import '../../l10n/l10n.dart' show currentL10n;
import '../netease/comment.dart' show NeteaseComment, NeteaseCommentPage;
import '../netease/netease_api.dart' show CoverItem, SearchResult;
import '../netease/track.dart';
import 'kuwo_types.dart';

export '../../apis/kuwo/core/cloud_sync.dart'
    show
        KwCloudList,
        KwCloudListPage,
        KwCloudResponse,
        kwCloudFavoriteBody,
        kwCloudUrl;
export '../../apis/kuwo/core/lyric.dart' show KwLyricResult;
export '../../apis/kuwo/core/request.dart' show KwApiException, KwAudioInfo;
export '../../apis/kuwo/modules/library.dart'
    show
        KwComment,
        KwCommentPage,
        KwLikedPlaylists,
        KwRank,
        kwLikedPlaylistFromJson;
export '../../apis/kuwo/modules/login.dart'
    show KwAccount, KwQrPoll, KwQrSession, KwQrState;
export '../../apis/kuwo/modules/search.dart'
    show KwAlbum, KwArtist, KwPlaylist, KwSong, kwSongFromCloudSong;
export 'kuwo_types.dart';

part 'api/kuwo_api_search.dart';
part 'api/kuwo_api_playback.dart';
part 'api/kuwo_api_auth.dart';

/// 门面基座：mixin 的 `on` 约束指向它（避免 `mixin ... on KuwoApi` 与
/// `KuwoApi ... with ...` 形成循环接口）。
///
/// 不持有网络状态：请求层每次现开连接；[ChangeNotifier] 只为登录态变化通知
/// 注册表 / 账号菜单（与 KG / QM 一致）。
abstract class _KuwoApiBase extends ChangeNotifier {}

/// KW 门面：搜索 / 播放解析 / 歌词 / 评论 / 登录（业务域见各 part 文件）。
class KuwoApi extends _KuwoApiBase
    with _KuwoSearchMixin, _KuwoPlaybackMixin, _KuwoAuthMixin {
  /// 会话校验（`loginserver.kuwo.cn/u.s?type=validate_ext`，成功 = 账号有效）。
  ///
  /// 纯查询，不做本地会话写入；返回 false 时由调用方决定是否登出。
  Future<bool> validateSession() async => kwSessionValid(kwUid(), kwSid());
}
