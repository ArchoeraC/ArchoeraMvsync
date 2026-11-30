// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../source_platform.dart';

// ── Bilibili ───────────────────────────────────────────────────────────

class _BilibiliSource extends SourcePlatform {
  @override
  String get source => 'bilibili';

  @override
  String label(AppLocalizations l10n) => l10n.platformBilibili;

  @override
  String get badgeLabel => 'BL';

  @override
  Color get badgeColor => const Color(0xFFFB7299);

  @override
  bool get searchable => true;

  /// B 站是视频搜索，混入歌曲聚合会明显污染结果；只在显式选择时使用。
  @override
  bool get inAggregate => false;

  @override
  bool get supportsCoverSearch => false;

  @override
  bool get searchCoolable => true;

  @override
  bool get downloadable => true;

  /// 下载需要登录：会员/付费内容以账号实际权限为准。
  @override
  bool get downloadRequiresLogin => true;

  @override
  bool get downloadFallbackSupported => true;

  @override
  bool get trackMenuArtistDownload => true;

  /// 只有评论区，没有本机红心。
  @override
  bool get trackMenuComment => true;

  @override
  CommentPlatform? get comments => commentPlatformFor(source);

  /// BL 资料库只提供「收藏」页（只读），不提供「我喜欢」；红心入口由
  /// `supportsLiked == false` 关闭。
  @override
  CollectionPlatform? get collections => collectionPlatform(source);

  /// UP 主详情页尚未接入：只显示「媒体详情 / 下载」。
  @override
  bool get trackMenuArtist => false;

  @override
  bool get trackMenuDetail => true;

  /// 长视频不整首拉入内存 / 不后台缓存整片，交给引擎直连流式播放。
  @override
  bool get streamDirectOnly => true;

  @override
  bool get songCacheable => false;

  @override
  bool get autoFallback => false;

  /// BL 直链带 `deadline`（签名有效期）：长视频 / 长时间暂停后再 seek 可能
  /// 过期。允许运行期按原曲重新解析并从当前进度续播（与 NT 直链同策略）。
  @override
  bool get urlExpiryRecoverable => true;

  @override
  List<String> get supportedQualities => const [
    'lq',
    'sq',
    'hq',
    'lossless',
    'hi-res',
  ];

  @override
  List<String> availableQualities(Track t, {String? maxQuality}) {
    final index = supportedQualities.indexOf(maxQuality ?? '');
    return index < 0
        ? supportedQualities
        : supportedQualities.sublist(0, index + 1);
  }

  /// 播放解析前未知，只声明「支持哪些档位」；解析后按实际最高档裁剪。
  @override
  ProviderListenable<AsyncValue<String?>>? maxQualityProvider(Track t) {
    final bvid = t.bilibili?.bvid ?? '';
    return bvid.isEmpty ? null : bilibiliQualityProvider(bvid);
  }

  @override
  String? qualityLabel(AppLocalizations l10n, Track t, {String? maxQuality}) =>
      switch (maxQuality) {
        'hi-res' => 'Hi-Res / FLAC',
        'lossless' => 'Dolby / FLAC',
        'hq' => '192K AAC',
        'sq' => '132K AAC',
        'lq' => '64K AAC',
        _ => 'AAC / FLAC / Dolby',
      };

  @override
  ({String label, bool lossless})? qualityBadge(
    Track t,
    AppLocalizations l10n, {
    String? maxQuality,
  }) => switch (maxQuality) {
    'hi-res' => (label: 'FLAC', lossless: true),
    'lossless' => (label: 'Dolby', lossless: false),
    'hq' => (label: '192K', lossless: false),
    'sq' => (label: '132K', lossless: false),
    'lq' => (label: '64K', lossless: false),
    _ => (label: 'AAC', lossless: false),
  };

  @override
  Map<String, String> get mediaHeaders => const {
    'User-Agent': kBilibiliUserAgent,
    'Referer': kBilibiliReferer,
  };

  @override
  String get songCacheReferer => kBilibiliReferer;

  @override
  bool loggedIn(dynamic ref) => ref.read(bilibiliApiProvider).isLoggedIn;

  @override
  ProviderListenable<Object?>? get authSignal =>
      bilibiliApiProvider.select<Object?>((s) => s.isLoggedIn);

  @override
  Future<void> login(BuildContext context) => showBilibiliLoginDialog(context);

  @override
  String searchErrorDetail(AppLocalizations l10n, Object? err) {
    if (err is BilibiliApiException) {
      return switch (err.kind) {
        BilibiliErrorKind.authRequired => l10n.bilibiliLoginRequired,
        BilibiliErrorKind.verificationRequired =>
          l10n.bilibiliVerificationRequired,
        BilibiliErrorKind.rateLimited => l10n.bilibiliRateLimited,
        BilibiliErrorKind.network => l10n.searchNetworkError,
        BilibiliErrorKind.unavailable =>
          err.message.isEmpty ? l10n.bilibiliUnavailable : err.message,
        BilibiliErrorKind.invalidResponse ||
        BilibiliErrorKind.invalidRequest => err.message,
      };
    }
    return '$err';
  }

  /// 统一区分 BL 的播放失败：无可用音轨 / 仅预览 / 登录 / 风控 / 网络。
  @override
  String? playbackErrorText(AppLocalizations l10n, Object? err) {
    if (err is! BilibiliApiException) return null;
    // 两者都落在 unavailable，但含义不同，先按错误文案区分。
    if (err.message == kBilibiliNoAudioMessage) {
      return l10n.bilibiliNoAudioTrack;
    }
    if (err.message == kBilibiliPreviewOnlyMessage) {
      return l10n.bilibiliPreviewOnly;
    }
    return switch (err.kind) {
      BilibiliErrorKind.authRequired => l10n.bilibiliLoginRequired,
      BilibiliErrorKind.verificationRequired =>
        l10n.bilibiliVerificationRequired,
      BilibiliErrorKind.rateLimited => l10n.bilibiliRateLimited,
      BilibiliErrorKind.network => l10n.searchNetworkError,
      BilibiliErrorKind.unavailable =>
        err.message.isEmpty ? l10n.bilibiliUnavailable : err.message,
      BilibiliErrorKind.invalidResponse ||
      BilibiliErrorKind.invalidRequest => err.message,
    };
  }

  @override
  Future<SearchResult<Track>> searchSongs(
    dynamic ref,
    String query, {
    required bool append,
    required int loaded,
    required int limit,
  }) {
    final page = append ? (loaded ~/ 20) + 1 : 1;
    return ref
        .read(bilibiliApiProvider)
        .searchSongs(query, page: page, limit: 20);
  }

  @override
  Future<String?> resolvePlayUrl(
    dynamic ref,
    Track track, {
    required String quality,
    String? streamingQuality,
    void Function(String message)? log,
  }) async {
    try {
      return await ref
          .read(bilibiliApiProvider)
          .resolvePlayUrl(track, quality: quality);
    } catch (e) {
      log?.call('Bilibili 解析失败: $e');
      rethrow;
    }
  }

  @override
  Future<Track> prepareForDownload(dynamic ref, Track t) =>
      ref.read(bilibiliApiProvider).prepareForDownload(t);

  @override
  Future<Track?> preparePlay(
    BuildContext context,
    dynamic ref,
    Track track,
  ) async {
    final api = ref.read(bilibiliApiProvider);
    final detail = await api.detailForTrack(track);
    if (!context.mounted) return null;
    if (detail.parts.length > 1) {
      return showBilibiliPartsDialog(context, track, detail, api: api);
    }
    return api.trackForPart(detail, detail.parts.first);
  }
}
