// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../track.dart';

/// HTML 实体反转义（KG 搜索结果含 `&amp;`、`&#039;` 等）。
String kgDecodeName(String? str) {
  if (str == null || str.isEmpty) return '';
  const map = {
    '&nbsp;': ' ',
    '&amp;': '&',
    '&lt;': '<',
    '&gt;': '>',
    '&quot;': '"',
    '&apos;': "'",
    '&#039;': "'",
  };
  final buf = StringBuffer();
  var rest = str;
  while (true) {
    final amp = rest.indexOf('&');
    if (amp < 0) {
      buf.write(rest);
      break;
    }
    buf.write(rest.substring(0, amp));
    final semi = rest.indexOf(';', amp);
    if (semi < 0) {
      buf.write(rest.substring(amp));
      break;
    }
    final entity = rest.substring(amp, semi + 1);
    buf.write(map[entity] ?? entity);
    rest = rest.substring(semi + 1);
  }
  return buf.toString();
}

/// trans_param.union_cover 含 `{size}` 占位，按需替换。
String? kgFillCover(String? url, int size) {
  if (url == null || url.isEmpty) return null;
  return url.replaceAll('{size}', '$size');
}

/// KG 歌曲品质信息（来自搜索结果：各档 hash + 文件大小）。
class KugouTrackInfo {
  const KugouTrackInfo({
    required this.hash,
    this.hashes = const {},
    this.sizes = const {},
    this.fileid,
    this.albumId,
    this.mixSongId,
    this.sort,
  });

  /// 主 hash（128k 档）。
  final String hash;

  /// 品质 key（'128k'/'320k'/'flac'/'flac24bit'）→ hash。
  final Map<String, String> hashes;

  /// 品质 key → 文件大小（字节）。
  final Map<String, int> sizes;

  /// 用户歌单中的 fileid（「我喜欢」等私有歌单条目；移除歌曲用）。
  final int? fileid;

  /// 专辑 id（添加至「我喜欢」时传参；缺省 0）。
  final int? albumId;

  /// mixsongid（添加至「我喜欢」时传参；缺省 0）。
  final int? mixSongId;

  /// 用户歌单中的收藏序号（「我喜欢」条目；服务端按添加时间递增，
  /// 越小越早——「我喜欢」列表按此升序 = 先收藏的在前，与KG App
  /// 展示顺序一致）。
  final int? sort;

  Map<String, dynamic> toJson() => {
    'hash': hash,
    'hashes': hashes,
    'sizes': sizes,
    'fileid': fileid,
    'albumId': albumId,
    'mixSongId': mixSongId,
    'sort': sort,
  };

  factory KugouTrackInfo.fromJson(Map<String, dynamic> json) => KugouTrackInfo(
    hash: json['hash']?.toString() ?? '',
    hashes:
        (json['hashes'] as Map?)?.map(
          (k, v) => MapEntry(k.toString(), v.toString()),
        ) ??
        const {},
    sizes:
        (json['sizes'] as Map?)?.map(
          (k, v) => MapEntry(k.toString(), (v as num).toInt()),
        ) ??
        const {},
    fileid: (json['fileid'] as num?)?.toInt(),
    albumId: (json['albumId'] as num?)?.toInt(),
    mixSongId: (json['mixSongId'] as num?)?.toInt(),
    sort: (json['sort'] as num?)?.toInt(),
  );

  /// 可用品质 key 列表。
  List<String> get available => hashes.keys.toList();

  /// 音质档位 → KG 品质 key（**精确档位**，不做跨档回退）。
  ///
  /// 回退只应发生在「取链」阶段（见 `KugouApi.resolvePlayUrl`）；标签 /
  /// 可选档位必须精确，否则 128k 曲目会被标成 HQ（历史 `hq` 回退到
  /// `128k` 导致）。
  static const _levelHashes = <String, String>{
    'sq': '128k',
    'hq': '320k',
    'lossless': 'flac',
    'hi-res': 'flac24bit',
  };

  /// 该音质档对应的品质 key（无该档返回 null）。
  String? keyFor(String level) {
    final q = _levelHashes[level];
    if (q == null) return null;
    final h = hashes[q];
    return h != null && h.isNotEmpty ? q : null;
  }

  /// 该音质档的 hash（无该档返回 null）。
  String? hashFor(String level) {
    final q = keyFor(level);
    return q != null ? hashes[q] : null;
  }

  /// 由档位 key 生成 [quality] 参数值（对齐 /v5/url 的 quality 枚举）。
  static String? qualityParam(String qualityKey) =>
      _kugouQualityParam[qualityKey];
}

/// QM 歌曲信息（source == 'qqmusic' 时存在；song_url 直链解析用）。
class QqMusicTrackInfo {
  const QqMusicTrackInfo({
    required this.mid,
    this.mediaMid = '',
    this.sizes = const {},
  });

  /// songmid（GetVkey 的 songmid 参数）。
  final String mid;

  /// media_mid（GetVkey filename 前缀拼文件名用；空则按 `mid+mid` 回退）。
  final String mediaMid;

  /// 各档文件大小（字节；key 128/320/flac，仅供参考）。
  final Map<String, int> sizes;

  Map<String, dynamic> toJson() => {
    'mid': mid,
    'mediaMid': mediaMid,
    'sizes': sizes,
  };

  factory QqMusicTrackInfo.fromJson(Map<String, dynamic> json) =>
      QqMusicTrackInfo(
        mid: json['mid']?.toString() ?? '',
        mediaMid: json['mediaMid']?.toString() ?? '',
        sizes:
            (json['sizes'] as Map?)?.map(
              (k, v) => MapEntry(k.toString(), (v as num).toInt()),
            ) ??
            const {},
      );
}

/// B 站视频信息（source == 'bilibili' 时存在）。
class BilibiliTrackInfo {
  const BilibiliTrackInfo({required this.bvid, this.cid, this.pageTitle});

  /// 视频 BV 号（`BV` + 10 位）。
  final String bvid;

  /// 当前分P cid（搜索阶段可能为空，播放/下载前补齐）。
  final String? cid;

  /// 分P标题（多P视频用于副标题）。
  final String? pageTitle;

  Map<String, dynamic> toJson() => {
    'bvid': bvid,
    'cid': cid,
    'pageTitle': pageTitle,
  };

  factory BilibiliTrackInfo.fromJson(Map<String, dynamic> json) =>
      BilibiliTrackInfo(
        bvid: json['bvid']?.toString() ?? '',
        cid: json['cid']?.toString(),
        pageTitle: json['pageTitle']?.toString(),
      );
}

/// QM 封面 URL（albumMid → y.gtimg.cn 图床）。
String qqCover(String? albumMid, [int size = 300]) {
  final mid = albumMid?.trim() ?? '';
  if (mid.isEmpty) return '';
  return 'https://y.gtimg.cn/music/photo_new/T002R${size}x$size'
      'M000$mid.jpg';
}
