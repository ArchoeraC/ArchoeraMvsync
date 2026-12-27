// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// QM（QM）播放音源服务（对齐 kugou/netease 服务形态的轻量封装）。
///
/// - 底层：apis/qqmusic（Dart 直连，musicu.fcg 明文 JSON + UA/comm 伪装）
/// - 登录：QM 扫码 → musickey 落盘到 host sessionStore（vault
///   加密，平台键 'qqmusic'）；cookie/uin 由 request 层自动注入
/// - 搜索 / 歌单 / 专辑 / 歌手 / 榜单 → 归一为 netease 的 [Track]/[CoverItem]
/// - 播放：song_url（music.vkey.GetVkey）多音质降级；访客可播免费曲，
///   VIP/无版权曲目按接口返回语义抛 [QqApiException]（不绕过）
///
/// 本类本身不持有网络状态（缓存走 apis 层 LRU），只做解析 + 登录态通知。
library;

import 'package:flutter/foundation.dart';

import '../../apis/qqmusic/api.dart';
import '../../apis/qqmusic/core/config.dart';
import '../../apis/qqmusic/core/request.dart';
import '../../l10n/l10n.dart' show currentL10n;
import '../netease/comment.dart';
import '../netease/netease_api.dart' show CoverItem, SearchResult;
import '../netease/track.dart';

part 'api/qqmusic_api_auth.dart';
part 'api/qqmusic_api_search.dart';
part 'api/qqmusic_api_playback.dart';
part 'api/qqmusic_api_library.dart';
part 'api/qqmusic_api_detail.dart';

/// QM 业务异常（resolve 失败 / 登录缺失等；message 可直接展示）。
///
/// [kind]/[code] 仅在请求层归一后携带（kind=risk 表示风控/限流拦截，code 为
/// outer/inner 业务码），供界面决定本地化文案与重试策略。
class QqApiException implements Exception {
  QqApiException(
    this.message, {
    this.kind,
    this.outerCode,
    this.innerCode,
    this.loginRequired = false,
  });

  final String message;
  final QmErrorKind? kind;
  final int? outerCode;
  final int? innerCode;

  /// 是否「需要登录」类错误（文案随语言变化，调用方不应匹配 message 文本）。
  final bool loginRequired;

  /// 展示用错误码（优先内码，其次外码）。
  int? get code => innerCode ?? outerCode;

  @override
  String toString() => message;
}

/// **实验开关**：QM「在线收藏」（红心同步）是否启用。
///
/// 在线红心 RPC（dirid=201 族）为社区逆向、非官方文档，存在接口失效 /
/// 风控风险。开启后：
/// - 已登录 QM 时，[QqMusicApi.likedSongs]/[likedSongmids] 拉在线红心并入；
/// - [QqMusicApi.like] 写在线红心；失败由红心控制器**回滚本地**并提示。
///
/// 无论本开关如何，**本机 QM 红心（app 本地「我喜欢」）始终可用**，不受
/// 在线成败影响。若某端点失效：可整体置 false 关闭在线收藏（本地不受
/// 影响），并参考 favorite.dart 顶部的调研来源替换端点族。
const bool kQqFavExperimental = true;

/// QM 登录资料（user_detail 归一）。
class QqMusicProfile {
  const QqMusicProfile({
    required this.userId,
    required this.nickname,
    this.avatarUrl = '',
    this.isVip = false,
    this.vipLevel = 0,
  });

  final String userId;
  final String nickname;
  final String avatarUrl;
  final bool isVip;
  final int vipLevel;
}

/// QM 服务的共享状态与解析辅助（供 part 文件的 mixin 共用）。
abstract class _QqMusicApiBase extends ChangeNotifier {
  /// 当前登录资料（null = 访客）；启动/登录后异步补齐。
  QqMusicProfile? _profile;
  QqMusicProfile? get profile => _profile;

  bool _profileLoading = false;

  /// 是否已登录（cookie 含 uin 与有效 key）。
  bool get isLoggedIn => qmHasQQMusicLogin();

  /// 登录 uin（未登录 '0'）。
  String get uin => qmGetQQMusicUin();

  // ── 解析辅助 ─────────────────────────────────────────────────────────

  /// 搜索等模块调用后的归一：把请求层错误转成带 kind/code 的 [QqApiException]，
  /// 让搜索页能区分「风控/限流」「网络」与普通业务错误并给出可读文案。
  Never _rethrow(Object err) {
    if (err is QqApiException) throw err;
    if (err is QmRequestException) {
      throw QqApiException(
        err.message,
        kind: err.kind,
        outerCode: err.outer,
        innerCode: err.inner,
      );
    }
    throw QqApiException('$err');
  }

  /// 包裹一次 QM 模块调用（搜索等），统一错误归一。
  Future<T> _guard<T>(Future<T> Function() run) async {
    try {
      return await run();
    } catch (err) {
      _rethrow(err);
    }
  }

  /// 归一歌曲 map → [Track]（封面统一升级 https，避免 `//`/`http://` 显示不出）。
  Track _toTrack(Map<String, dynamic> song, {String? cover}) {
    final coverField = song['cover'];
    final coverOriginal = song['coverOriginal'];
    return Track.fromQqMusicSong(<String, dynamic>{
      ...song,
      if (coverField != null) 'cover': qmNormalizeCover(coverField.toString()),
      if (coverOriginal != null)
        'coverOriginal': qmNormalizeCover(coverOriginal.toString()),
    }, cover: cover == null ? null : qmNormalizeCover(cover));
  }
}

/// 搜索请求统一入口（QM 模块协议）。
class QqMusicApi extends _QqMusicApiBase
    with
        _QqAuthMixin,
        _QqSearchMixin,
        _QqPlaybackMixin,
        _QqLibraryMixin,
        _QqDetailMixin {
  QqMusicApi();

  /// 榜单分类（topid → 名称/封面）；QM 固定榜单入口。
  static const leaderboardCategories = <CoverItem>[
    CoverItem(id: '26', title: 'QM巅峰榜·流行', trackCount: 100),
    CoverItem(id: '27', title: '新歌榜', trackCount: 100),
    CoverItem(id: '62', title: '热歌榜', trackCount: 100),
    CoverItem(id: '4', title: '飙升榜', trackCount: 100),
  ];
}

/// 从 QM 模块响应体中提取 map 列表（非 Map/非 List 返回空）。
List<Map<String, dynamic>> _extractList(Object? body, String key) {
  if (body is! Map) return const [];
  final raw = body[key];
  if (raw is! List) return const [];
  return raw.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
}

/// 从 QM 模块响应体中提取总数（缺失/不可解析按 0）。
int _extractTotal(Object? body) {
  if (body is! Map) return 0;
  final t = body['total'];
  if (t is num) return t.toInt();
  return int.tryParse('$t') ?? 0;
}
