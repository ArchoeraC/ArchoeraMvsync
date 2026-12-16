// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 统一「音源注册表」：把**搜索 / 播放解析 / 元信息**三类能力收敛到一个
/// [SourcePlatform] 接口，UI 与播放管线只面向本文件的接口，不再出现
/// `switch (track.source)` 之类的具体平台分支。
///
/// 与既有注册表的关系（本文件是**组合者**，不替换它们）：
/// - 评论能力 → `widgets/dialogs/comment_platform.dart` 的 `CommentPlatform`；
/// - 收藏 / 我喜欢 → `widgets/dialogs/collection_platform.dart` 的 `CollectionPlatform`；
/// - 歌词能力 → `services/lyrics/engine/lyric_source.dart` 的 `LyricSource` 管线。
///
/// 每个适配器负责该源的全部差异：标签 / 启用 / 登录态、搜索、播放 URL 解析、
/// 详情弹窗，以及组合能力访问器；**新增音源 = 实现一个 [SourcePlatform] 并放进
/// [_all]**，各调用点无需改动。
///
/// 说明：注册表按 [Track.source] 取值（`netease` / `kugou` / `kuwo` /
/// `qqmusic` / `bilibili` / `local` / `streaming`；不含 subsonic）。
library;

import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:material_ui/material_ui.dart';

import '../../l10n/generated/app_localizations.dart';
import '../../l10n/l10n.dart';
import '../../stores/app_prefs.dart';
import '../../stores/providers.dart';
import '../../widgets/dialogs/bilibili_login_dialog.dart';
import '../../widgets/dialogs/bilibili_parts_dialog.dart';
import '../../widgets/dialogs/collection_platform.dart';
import '../../widgets/dialogs/comment_platform.dart';
import '../../widgets/dialogs/kugou_login_button.dart';
import '../../widgets/dialogs/kuwo_login_dialog.dart';
import '../../widgets/dialogs/netease_login_dialog.dart';
import '../../widgets/dialogs/qqmusic_login_dialog.dart';
import '../../widgets/dialogs/track_list_dialog.dart';
import '../../apis/bilibili/core/config.dart'
    show kBilibiliReferer, kBilibiliUserAgent;
import '../../apis/bilibili/core/request.dart'
    show BilibiliApiException, BilibiliErrorKind;
import '../../apis/bilibili/modules/playurl.dart'
    show kBilibiliNoAudioMessage, kBilibiliPreviewOnlyMessage;
import '../../apis/qqmusic/core/request.dart' show QmErrorKind;
import '../kugou/kugou_api.dart' show KugouApi;
import '../kuwo/kuwo_api.dart' show KuwoApi, KwApiException;
import '../lyrics/engine/lyric_source.dart';
import '../qqmusic/qqmusic_api.dart' show QqApiException;
import '../lyrics/sources/kugou_lyric_source.dart';
import '../lyrics/sources/kuwo_lyric_source.dart';
import '../lyrics/sources/local_lyric_source.dart';
import '../lyrics/sources/netease_lyric_source.dart';
import '../lyrics/sources/qqmusic_lyric_source.dart';
import '../lyrics/sources/streaming_lyric_source.dart';
import 'metadata_editor.dart';
import '../netease/netease_api.dart';
import '../netease/track.dart';
import '../../utils/format.dart';
import '../streaming/streaming_client.dart';
import '../streaming/streaming_http.dart';
import '../streaming/streaming_provider.dart';
import '../streaming/streaming_quality.dart';
import '../streaming/streaming_session.dart';

part 'platforms/unknown_source.dart';
part 'platforms/netease_source.dart';
part 'platforms/kugou_source.dart';
part 'platforms/kuwo_source.dart';
part 'platforms/qq_source.dart';
part 'platforms/bilibili_source.dart';
part 'platforms/local_source.dart';
part 'platforms/streaming_source.dart';

/// 搜索结果的类别（专辑 / 歌手 / 歌单；歌曲单独走 [SourcePlatform.searchSongs]）。
///
/// 用公开枚举替代搜索页私有的 `_SearchTab`，让适配器无需依赖页面实现。
enum SourceSearchKind { song, album, artist, playlist }

/// 统一音质档位（低 → 高）；各源共享的词表，注册表按源裁剪。
const audioQualityLevels = <String>['lq', 'sq', 'hq', 'lossless', 'hi-res'];

/// 单个音源的统一适配器。
abstract class SourcePlatform {
  /// 平台标识（与 `Track.source` 对齐）。
  String get source;

  /// 平台展示名（本地化）；未知源回退为 [source] 本身。
  String label(AppLocalizations l10n) => source;

  /// 是否启用（实验源由设置开关控制；默认恒启用）。
  bool enabled(dynamic ref) => true;

  /// 是否已登录（需要登录的平台覆写；本地 / 流媒体恒 true）。
  bool loggedIn(dynamic ref) => true;

  /// 登录动作（弹对应平台登录框）。
  Future<void> login(BuildContext context) async {}

  /// 登录态信号（页面据此监听并在变化时重置/重载）。
  ProviderListenable<Object?>? get authSignal => null;

  /// 是否出现在「搜索音源下拉」中（local / streaming 无搜索能力 → false）。
  bool get searchable => true;

  /// 是否支持专辑 / 歌手 / 歌单封面搜索（B 站只有视频，搜索页据此隐藏 Tab）。
  bool get supportsCoverSearch => true;

  /// 是否参与搜索页 `'all'` 聚合。
  bool get inAggregate => true;

  /// 搜索失败后是否需要退避（防连打触发风控；QM 覆写为 true）。
  bool get searchCoolable => false;

  /// 搜索失败的用户可见说明（默认原始异常；QM 覆写为分类文案）。
  String searchErrorDetail(AppLocalizations l10n, Object? err) => '$err';

  /// 播放失败的用户可见说明（平台专属）；null = 调用方回退到原始异常文本。
  ///
  /// 与 [searchErrorDetail] 分开：搜索给搜索页用，本方法给播放链路用；各源自行
  /// 覆写，UI 不做平台分支（与评论适配器的注册表机制一致）。
  String? playbackErrorText(AppLocalizations l10n, Object? err) => null;

  /// 下载器（Rust）回退是否支持本源；QQMusic 明确不支持。
  bool get downloadFallbackSupported => true;

  /// 下载回退不支持本源时的诊断日志（仅 [downloadFallbackSupported] == false 会用到）。
  String downloadUnsupportedLog(Track t) => '下载回退不支持 $source: ${t.title}';

  /// 是否支持下载到本地。
  bool get downloadable => false;

  /// 下载前是否要求登录（KG / NT）。
  bool get downloadRequiresLogin => false;

  /// 下载是否恒取原文件、无音质档（流媒体服务端 `format=raw`）。
  bool get downloadDirectOnly => false;

  /// 入队前的曲目预处理（如 KG 补 hash）。
  Future<Track> prepareForDownload(dynamic ref, Track t) async => t;

  /// 通用曲目右键菜单是否显示「红心 / 评论区 / 添加到歌单」（NT / KG）。
  bool get trackMenuLikeComment => false;

  /// 通用曲目右键菜单是否显示「评论」（默认跟随 [trackMenuLikeComment]）。
  ///
  /// B 站等只有评论、没有本地红心的源单独覆写为 true。
  bool get trackMenuComment => trackMenuLikeComment;

  /// 通用曲目右键菜单是否显示「查看歌手 / 媒体详情 / 下载」（NT / KG / QM）。
  bool get trackMenuArtistDownload => false;

  /// 是否显示「查看歌手」（默认随 [trackMenuArtistDownload]；B 站 UP 主详情未接）。
  bool get trackMenuArtist => trackMenuArtistDownload;

  /// 是否显示「媒体详情」（默认随 [trackMenuArtistDownload]）。
  bool get trackMenuDetail => trackMenuArtistDownload;

  /// 播放时是否必须以「引擎直连流式」处理（跳过整首内存门禁）。流媒体为真。
  bool get streamDirectOnly => false;

  /// 下载前该曲目是否已具备所需信息（KG 需品质 hash）；默认 true。
  bool downloadTrackReady(Track t) => true;

  /// 聚合搜索建议中是否显示来源标点（KG 为真）。
  bool get suggestBadge => false;

  // ── 搜索能力 ──────────────────────────────────────────────────────

  /// 搜索单曲。[append] 追加下一页；[loaded] 为该源已累计条数；[limit] 每页条数。
  Future<SearchResult<Track>> searchSongs(
    dynamic ref,
    String query, {
    required bool append,
    required int loaded,
    required int limit,
  }) async => const SearchResult<Track>(items: [], total: 0, hasMore: false);

  Future<SearchResult<CoverItem>> searchAlbums(
    dynamic ref,
    String query, {
    required bool append,
    required int loaded,
    required int limit,
  }) async =>
      const SearchResult<CoverItem>(items: [], total: 0, hasMore: false);

  Future<SearchResult<CoverItem>> searchArtists(
    dynamic ref,
    String query, {
    required bool append,
    required int loaded,
    required int limit,
  }) async =>
      const SearchResult<CoverItem>(items: [], total: 0, hasMore: false);

  Future<SearchResult<CoverItem>> searchPlaylists(
    dynamic ref,
    String query, {
    required bool append,
    required int loaded,
    required int limit,
  }) async =>
      const SearchResult<CoverItem>(items: [], total: 0, hasMore: false);

  /// 按 [kind] 分派的封面搜索（专辑 / 歌手 / 歌单）。
  Future<SearchResult<CoverItem>> searchCover(
    dynamic ref,
    String query, {
    required SourceSearchKind kind,
    required bool append,
    required int loaded,
    required int limit,
  }) => switch (kind) {
    SourceSearchKind.album => searchAlbums(
      ref,
      query,
      append: append,
      loaded: loaded,
      limit: limit,
    ),
    SourceSearchKind.artist => searchArtists(
      ref,
      query,
      append: append,
      loaded: loaded,
      limit: limit,
    ),
    SourceSearchKind.playlist => searchPlaylists(
      ref,
      query,
      append: append,
      loaded: loaded,
      limit: limit,
    ),
    SourceSearchKind.song => throw ArgumentError(
      'searchCover 不支持歌曲类别，请用 searchSongs',
    ),
  };

  // ── 播放能力 ──────────────────────────────────────────────────────

  /// 把 [track] 按 [quality] 解析为可播放 URL；不可用 → null。
  ///
  /// [streamingQuality] 仅流媒体源使用（null = 读全局偏好）；[log] 为可选
  /// 诊断日志回调。
  Future<String?> resolvePlayUrl(
    dynamic ref,
    Track track, {
    required String quality,
    String? streamingQuality,
    void Function(String message)? log,
  });

  /// 播放前预处理（分P选择等）；返回 null = 用户取消。
  ///
  /// 默认原样返回；B 站等多分P音源在这里弹选择框并补齐身份。
  Future<Track?> preparePlay(
    BuildContext context,
    dynamic ref,
    Track track,
  ) async => track;

  // ── 播放辅助（歌曲缓存 / 自动换源 / 元数据补齐） ──────────────────

  /// 是否使用磁盘歌曲缓存（NT / KG）。
  bool get songCacheable => false;

  /// 歌曲缓存键用的曲目 id（KG 用 hash；其余用 [Track.id]）。
  String songCacheId(Track t) => t.id;

  /// 歌曲缓存落盘时携带的 Referer（可空串）。
  String get songCacheReferer => '';

  /// 本源音频拉流（内存源 / 缓存下载）需附加的请求头。
  ///
  /// 默认空；个别音源需要专用标识头时在此覆写。
  Map<String, String> get mediaHeaders => const {};

  /// 播放失败时是否允许自动换源（搜索另一平台同名曲重试）。
  /// local / streaming 不参与。
  bool get autoFallback => true;

  /// 播放 URL 是否可能过期：引擎**运行期**报源错误时，是否允许重新解析同一
  /// 曲目并从当前进度续播。默认 false；NT 的签名直链会过期，覆写为 true。
  bool get urlExpiryRecoverable => false;

  /// 自动换源的候选曲目（搜索另一平台）。[autoFallback] 为 false 时不调用。
  Future<List<Track>> fallbackCandidates(dynamic ref, Track t) async =>
      const [];

  /// 播放前的展示元数据补齐（如实验源用其它源补全）；默认原样返回。
  Future<Track> enrichMetadata(dynamic ref, Track t) async => t;

  // ── 媒体信息（右键「媒体详细信息」弹窗） ──────────────────────────

  /// 该源特有的音质描述（如 KG 品质链 + 体积）；无 → null。
  ///
  /// [maxQuality] 为已归一化的「实际最高档」（异步源由 [maxQualityProvider]
  /// 预取后回填）；null = 未知 / 不适用。
  String? qualityLabel(AppLocalizations l10n, Track t, {String? maxQuality}) =>
      null;

  /// 由曲目元数据估算的文件体积（如 KG 各档 sizes 的最优项）；无 → null。
  int? estimatedFileSize(Track t) => null;

  /// 聚合列表来源小徽标的短标签（空 = 不显示）。
  String get badgeLabel => '';

  /// 来源小徽标底色。
  Color get badgeColor => const Color(0x00000000);

  /// 可用最高音质徽标（label + 是否无损档）；null = 无信息（不显示）。
  ///
  /// 默认由 [Track.quality] 反推；各源可覆写（KG hash 链 / QM 文件大小）。
  ({String label, bool lossless})? qualityBadge(
    Track t,
    AppLocalizations l10n, {
    String? maxQuality,
  }) => qualityLevelBadge(t.quality, l10n);

  // ── 音质选择注册表 ────────────────────────────────────────────────

  /// 本源声明的可选音质档位（低 → 高）；默认全档，特殊源覆写。
  List<String> get supportedQualities => audioQualityLevels;

  /// 本源针对 [t] 的可选档位（在 [supportedQualities] 基础上按曲目实际能力
  /// 裁剪，如 KG 按品质 hash）。[maxQuality] 为已归一化的
  /// 实际最高档（未知 → null，按全档展示）。
  List<String> availableQualities(Track t, {String? maxQuality}) =>
      supportedQualities;

  /// 本源「实际最高档」的异步来源；同步可得的源返回 null。播放页 / 详情弹窗
  /// 据此预取后回填 [availableQualities] 与 [qualityLabel]，调用方无需感知具体
  /// 音源。
  ProviderListenable<AsyncValue<String?>>? maxQualityProvider(Track t) => null;

  // ── 组合能力访问器 ────────────────────────────────────────────────

  /// 该源的「收藏 / 我喜欢」适配器；无收藏能力（local / streaming）→ null。
  CollectionPlatform? get collections => null;

  /// 该源的评论适配器（`CommentPlatform`，来自
  /// `widgets/dialogs/comment_platform.dart`）；无 → null。
  CommentPlatform? get comments => null;

  /// 该源的「元数据（标签）编辑」适配器（`MetadataEditor`，来自
  /// `services/source/metadata_editor.dart`）；无 → null。
  ///
  /// 目前只有本地文件源实现。UI（右键菜单 / 详情弹窗 / 批量编辑）据此决定
  /// 是否暴露编辑入口，不写 `source == 'local'` 分支。
  MetadataEditor? get metadataEditor => null;

  /// 便捷判定：本源是否支持编辑 [t] 的元数据（本地文件需有路径）。
  bool canEditMetadata(Track t) => metadataEditor?.supports(t) ?? false;

  /// 该源对应的歌词来源（复用现有 `services/lyrics` 管线）；无 → 空列表。
  List<LyricSource> lyricSources(dynamic ref) => const [];

  /// 是否支持 AMLL DB TTML 覆盖歌词（目录见 `apis/lyric/ttml.dart`）。
  bool get supportsTtml => false;

  /// AMLL DB 平台目录（`%p`）：NT `ncm-lyrics` / QM `qq-lyrics`。
  String get ttmlPath => '';

  /// AMLL DB TTML 候选 id（默认 [trackId]；QM 额外用 mid）。
  List<String> ttmlCandidateIds(Track t, String? trackId) => [
    if (trackId != null && trackId.isNotEmpty) trackId,
  ];

  // ── 详情弹窗 ──────────────────────────────────────────────────────

  /// 点击搜索结果的封面项时打开对应详情弹窗（专辑 / 歌手 / 歌单）。
  void openCover(
    BuildContext context,
    dynamic ref,
    SourceSearchKind kind,
    CoverItem item,
  ) {}

  /// 把「搜索建议」条目解析为可播放曲目 + 直链。
  ///
  /// 建议条目字段精简（多为标题/歌手），播放前需按来源补齐完整曲目并解析
  /// URL（NT 取 song_detail；KG 按歌名取 hash）。无建议能力的源返回 null。
  Future<({Track track, String? url})?> resolveSuggestSong(
    dynamic ref,
    SuggestSongItem song,
  ) async => null;
}

/// 按 `Track.source` 取适配器；未注册源回退为「未知源」（保持既有行为：
/// 播放解析返回 null 并记录「暂不支持的播放源」，标签回退为 source）。
SourcePlatform sourcePlatform(String source) =>
    _registry[source] ?? _UnknownSourcePlatform(source);

/// 已启用且可搜索的平台（顺序即搜索音源下拉顺序）。
List<SourcePlatform> sourcePlatforms(dynamic ref) =>
    _all.where((p) => p.searchable && p.enabled(ref)).toList(growable: false);

/// 用户设置的默认搜索音源；`auto` / 不可搜索 / 未启用时返回 [fallback]。
String preferredSearchSource(dynamic ref, {String fallback = 'netease'}) {
  final prefs = ref.read(appPrefsProvider) as AppPrefs;
  final preferred = prefs.defaultSource;
  if (preferred == autoDefaultSource) return fallback;
  final adapter = sourcePlatform(preferred);
  if (!adapter.searchable || !adapter.enabled(ref)) return fallback;
  return preferred;
}

/// 全部已注册平台（含 local / streaming；歌词管线等内部枚举用）。
List<SourcePlatform> allSourcePlatforms() => List.unmodifiable(_all);

/// 参与 `'all'` 聚合的**已启用**来源（顺序即聚合顺序）。
List<String> aggregateSources(dynamic ref) => [
  for (final p in _all)
    if (p.inAggregate && p.enabled(ref)) p.source,
];

/// 参与 `'all'` 聚合的**全部**来源（含当前被关闭的实验源；用于预置游标表键）。
List<String> aggregateSourceKeys() => [
  for (final p in _all)
    if (p.inAggregate) p.source,
];

/// 该源是否有「收藏 / 我喜欢」能力（供 canLike 等判定，避免硬编码平台列表）。
bool sourceSupportsLike(String source) {
  if (!hasCollectionAdapter(source)) return false;
  final adapter = sourcePlatform(source).collections;
  return adapter != null && adapter.supportsLiked;
}

/// 收藏操作失败提示文案（由该源的收藏适配器提供；无适配器回退 NT 文案）。
String likeFailedTextFor(String source, AppLocalizations l10n) =>
    sourcePlatform(source).collections?.likeFailedText(l10n) ??
    l10n.toastLoginRequiredNetease;

/// 该源是否支持评论区（B 站评论区也支持打开）。
bool sourceSupportsComment(String source) =>
    sourcePlatform(source).trackMenuComment;

/// 由 [TrackQuality] 反推等级短码：无损编解码器 → Hi-Res（sr≥96k 且 24bit）
/// / 无损；否则按 bitrate 分档（≥320k HQ / ≥192k SQ / LQ）。
({String label, bool lossless})? qualityLevelBadge(
  TrackQuality? q,
  AppLocalizations l10n,
) {
  if (q == null || q.codec.isEmpty || q.codec == 'unknown') return null;
  const losslessCodecs = {
    'flac',
    'alac',
    'ape',
    'wav',
    'aiff',
    'wavpack',
    'tta',
  };
  if (losslessCodecs.contains(q.codec.toLowerCase())) {
    if (q.sampleRate >= 96000 && q.bitsPerSample >= 24) {
      return (label: 'Hi-Res', lossless: true);
    }
    return (label: 'Lossless', lossless: true);
  }
  final kbps = q.bitRate / 1000;
  if (kbps >= 320) return (label: 'HQ', lossless: false);
  if (kbps >= 192) return (label: 'SQ', lossless: false);
  return (label: 'LQ', lossless: false);
}

final List<SourcePlatform> _all = [
  _NeteaseSource(),
  _KugouSource(),
  _KuwoSource(),
  _QqSource(),
  _BilibiliSource(),
  _LocalSource(),
  _StreamingSource(),
];

final Map<String, SourcePlatform> _registry = {
  for (final p in _all) p.source: p,
};

/// 流媒体服务端是否支持转码（按 serverId 缓存；失败只探测一次，避免重复坏 URL）。
final Map<String, bool> _streamTranscodeSupport = <String, bool>{};
