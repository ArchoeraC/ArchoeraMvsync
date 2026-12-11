// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// QM 歌曲对象归一（单一映射器）——专辑 / 歌手 / 搜索 / 红心 / 榜单共用。
///
/// 各模块此前各自复制一份 `_mapSong` + `_numOf` + `_firstOf`，差异其实只有
/// 「取键顺序」与「条件字段的有无」，全部收进 [QmSongMapConfig]：
/// - 键别名（`title`/`name`、`mid`/`songmid`、`albummid`/`albumMid` 等）；
/// - 是否输出 `artists` / `mediaMid` / `pay` / 音质字段 / 封面；
/// - `sizeHiRes` 优先取 `size_hires`（桌面搜索协议）还是仅取 `size_new`。
///
/// 映射结果的键名、类型与缺省值是各模块的对外契约，必须与历史本地实现逐字段
/// 一致；调整这里的默认值等于同时改所有模块的返回值。
library;

import 'config.dart';

/// 歌曲映射配置：按模块响应形态勾选字段、声明取键顺序。
class QmSongMapConfig {
  const QmSongMapConfig({
    this.nameKeys = const ['title'],
    this.albumNameKeys = const ['name'],
    this.midKeys = const ['mid'],
    this.albumMidSongKeys = const [],
    this.mediaMidSongKeys = const [],
    this.withArtists = true,
    this.withMediaMid = true,
    this.withPay = true,
    this.withSizes = true,
    this.withHiResDetail = true,
    this.withCover = false,
    this.preferSizeHires = false,
    this.coverFieldsLast = false,
  });

  /// 精简形态：只输出 `id/mid/name/artist/album/albumMid/duration`。
  ///
  /// 榜单（`songInfoList`）与单曲详情用它——这两处的历史实现没有
  /// `artists` / `mediaMid` / `pay` / 音质 / 封面字段。
  static const brief = QmSongMapConfig(
    withArtists: false,
    withMediaMid: false,
    withPay: false,
    withSizes: false,
    withHiResDetail: false,
  );

  /// 歌曲名取键顺序（如红心列表的 fcgi 旧字段是 `['name', 'title']`）。
  final List<String> nameKeys;

  /// 专辑名取键顺序（`album.name` / `album.title`）。
  final List<String> albumNameKeys;

  /// songmid 取键顺序（`['mid', 'songmid']`）。
  final List<String> midKeys;

  /// `albumMid` 在 `album.mid` 缺失后，再回落到 `song` 上的这些键。
  final List<String> albumMidSongKeys;

  /// `mediaMid` 在 `file.media_mid` 缺失后，再回落到 `song` 上的这些键。
  final List<String> mediaMidSongKeys;

  /// 输出 `artists`（歌手原始数组）。
  final bool withArtists;

  /// 输出 `mediaMid`（取流用）。
  final bool withMediaMid;

  /// 输出 `pay`（`payalbum` / `payplay`）。
  final bool withPay;

  /// 输出 `size128`~`sizeOgg` 与 `sizeHiRes`。
  final bool withSizes;

  /// 输出 `hiResSampleRate` / `hiResBitDepth`。
  final bool withHiResDetail;

  /// 输出 `cover` / `coverOriginal`（由 album mid / pmid 拼 CDN URL）。
  final bool withCover;

  /// `sizeHiRes` 优先取 `file.size_hires`，否则只取 `file.size_new` 首项。
  final bool preferSizeHires;

  /// 封面字段（`cover` / `coverOriginal`）是否排在结果 Map 的末尾。
  ///
  /// 默认 `false`：紧随 `albumMid`（红心列表的历史顺序）；搜索模块为 `true`，
  /// 保持其重构前「封面在音质字段之后」的键插入顺序。
  final bool coverFieldsLast;
}

/// 把 QM `songInfo` 归一为上层统一的歌曲对象。
///
/// [albumMidFallback] 仅在 `album.mid` 与
/// [QmSongMapConfig.albumMidSongKeys] 都没取到时兜底（专辑列表按请求的
/// albumMid 回填，让缺失该字段的曲目也能合成封面）。
Map<String, dynamic> qmMapSong(
  Map song, {
  QmSongMapConfig config = const QmSongMapConfig(),
  String albumMidFallback = '',
}) {
  final singer = song['singer'] as List?;
  final album = song['album'];
  final file = song['file'];
  final albumMap = album is Map ? album : const <String, dynamic>{};
  final fileMap = file is Map ? file : const <String, dynamic>{};
  final pay = song['pay'];
  final payMap = pay is Map ? pay : const <String, dynamic>{};
  final priceAlbum = (payMap['price_album'] as num?)?.toInt() ?? 0;
  final payMonth = (payMap['pay_month'] as num?)?.toInt() ?? 0;

  final albumMid = _pick(<Object?>[
    albumMap['mid'],
    ...config.albumMidSongKeys.map((key) => song[key]),
  ], fallback: albumMidFallback);
  // 只有输出封面时才需要 pictureMid：`album.mid` 在异常响应里可能不是字符串，
  // 不做封面拼接的模块（专辑 / 歌手 / 榜单 / 详情）保持历史行为、不触碰它。
  final pictureMid = config.withCover
      ? (albumMid.isNotEmpty ? albumMid : (albumMap['pmid'] ?? ''))
      : '';
  final sizeHires = qmNumOf(fileMap['size_hires']);
  final sizeHiRes = config.preferSizeHires && sizeHires > 0
      ? sizeHires
      : qmFirstOf(fileMap['size_new']);

  return <String, dynamic>{
    'id': '${song['id'] ?? ''}',
    'mid': _pick(config.midKeys.map((key) => song[key])),
    'name': _pick(config.nameKeys.map((key) => song[key])),
    'artist': qmFormatSingerName(singer),
    if (config.withArtists) 'artists': singer ?? const [],
    'album': _pick(config.albumNameKeys.map((key) => albumMap[key])),
    'albumMid': albumMid,
    if (config.withCover && !config.coverFieldsLast)
      ..._coverFields(pictureMid),
    'duration': ((song['interval'] as num?) ?? 0) * 1000,
    if (config.withMediaMid)
      'mediaMid': _pick(<Object?>[
        fileMap['media_mid'],
        ...config.mediaMidSongKeys.map((key) => song[key]),
      ]),
    if (config.withPay)
      'pay': {
        'payalbum': payMonth == 0 && priceAlbum > 0 ? 1 : 0,
        'payplay': (payMap['pay_play'] as num?)?.toInt() ?? 0,
      },
    if (config.withSizes) ...<String, dynamic>{
      'size128': qmNumOf(fileMap['size_128mp3']),
      'size320': qmNumOf(fileMap['size_320mp3']),
      'sizeApe': qmNumOf(fileMap['size_ape']),
      'sizeFlac': qmNumOf(fileMap['size_flac']),
      'sizeOgg': qmNumOf(fileMap['size_192ogg']),
      'sizeHiRes': sizeHiRes,
    },
    if (config.withHiResDetail) ...<String, dynamic>{
      'hiResSampleRate': qmNumOf(fileMap['hires_sample']),
      'hiResBitDepth': qmNumOf(fileMap['hires_bitdepth']),
    },
    if (config.withCover && config.coverFieldsLast) ..._coverFields(pictureMid),
  };
}

/// 封面字段（CDN 300 / 800 两档）；[pictureMid] 为空时不拼 URL。
Map<String, dynamic> _coverFields(dynamic pictureMid) => <String, dynamic>{
  'cover': pictureMid.isEmpty
      ? ''
      : 'https://y.gtimg.cn/music/photo_new/T002R300x300M000$pictureMid.jpg',
  'coverOriginal': pictureMid.isEmpty
      ? ''
      : 'https://y.gtimg.cn/music/photo_new/T002R800x800M000$pictureMid.jpg',
};

/// 从 `songList: [{songInfo: {...}}]` 解出歌曲对象列表。
///
/// 专辑（`music.musichallAlbum.AlbumSongList`）与歌手
/// （`GetSingerSongList`）的列表同构；`mid` 缺失的条目按历史行为跳过。
List<Map<String, dynamic>> qmSongsFromSongList(
  Object? songList, {
  QmSongMapConfig config = const QmSongMapConfig(),
  String albumMidFallback = '',
}) {
  final entries = (songList as List?) ?? const [];
  final songs = <Map<String, dynamic>>[];
  for (final entry in entries.whereType<Map>()) {
    final song = entry['songInfo'];
    if (song is! Map) continue;
    final mid = song['mid'];
    if (mid == null || '$mid'.isEmpty) continue;
    songs.add(
      qmMapSong(song, config: config, albumMidFallback: albumMidFallback),
    );
  }
  return songs;
}

/// 数字归一：`num` 取整，字符串尽力解析，其它 / null → 0。
int qmNumOf(dynamic v) =>
    v is num ? v.toInt() : (v != null ? int.tryParse('$v') ?? 0 : 0);

/// 取列表首元素的数字（`size_new` 一类按档位排列的数组字段）。
int qmFirstOf(dynamic list) =>
    list is List && list.isNotEmpty ? qmNumOf(list.first) : 0;

/// 依次取第一个非 null 值；全为 null 时返回 [fallback]。
dynamic _pick(Iterable<Object?> values, {Object? fallback = ''}) {
  for (final value in values) {
    if (value != null) return value;
  }
  return fallback;
}
