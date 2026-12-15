// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// KW 门面的曲目附加信息（`Track.kuwo` 承载）。
///
/// 协议层（`apis/kuwo`）只吐原始条目，这里补齐播放链路需要的东西：
///
/// - [mInfo]：`MINFO` 音质描述串，决定可选档位与「最高档」徽标；
/// - [fileSize]：`MINFO` 首档体积，详情弹窗展示；
/// - [pay]：`fpay` 付费位（VIP / 购买曲目）；
/// - [artistId] / [albumId]：右键「查看歌手 / 专辑」用。
///
/// 序列化进 `Track.toJson`，历史 / 收藏快照恢复后仍能直接取流。
library;

import '../../apis/kuwo/core/parse.dart';
import '../../apis/kuwo/modules/search.dart';

/// KW 曲目附加信息。
class KuwoTrackInfo {
  const KuwoTrackInfo({
    required this.rid,
    this.artistId = '',
    this.albumId = '',
    this.mInfo = '',
    this.fileSize,
    this.pay = false,
  });

  /// 曲目 rid（纯数字串；取流主键）。
  final String rid;

  final String artistId;
  final String albumId;

  /// `MINFO` 音质描述串（空 = 服务端未下发档位信息）。
  final String mInfo;

  /// 首选档体积（字节）。
  final int? fileSize;

  /// 是否付费曲目（无全曲权益时取流会被降级）。
  final bool pay;

  /// 服务端声明的最高档（lq/sq/hq/lossless/hi-res；无信息 → null）。
  String? get maxLevel => kwLevelFromMInfo(mInfo);

  /// 是否具备某档位（`hq` 需 320k mp3；`lossless` 需 flac；`hi-res` 需
  /// ≥1000kflac）。
  bool hasLevel(String level) {
    final parsed = parseKwMInfo(mInfo);
    if (parsed.isEmpty) return false;
    bool any(bool Function(int bitrate, String format) test) =>
        parsed.any((e) => test(e.bitrate, e.format));
    bool isFlac(int b, String f) => f == 'flac' || f == 'mflac';
    bool hiRes = any((b, f) => isFlac(b, f) && b >= 1000);
    bool lossless = hiRes || any((b, f) => isFlac(b, f) || f == 'ape');
    switch (level) {
      case 'hi-res':
        return hiRes;
      case 'lossless':
        return lossless;
      case 'hq':
        return any((b, f) => f == 'mp3' && b >= 320);
      case 'sq':
        return any((b, f) => f == 'mp3' && b >= 192);
      case 'lq':
        return any((b, f) => f == 'mp3' && b >= 128);
      default:
        return false;
    }
  }

  KuwoTrackInfo copyWith({
    String? artistId,
    String? albumId,
    String? mInfo,
    int? fileSize,
    bool? pay,
  }) => KuwoTrackInfo(
    rid: rid,
    artistId: artistId ?? this.artistId,
    albumId: albumId ?? this.albumId,
    mInfo: mInfo ?? this.mInfo,
    fileSize: fileSize ?? this.fileSize,
    pay: pay ?? this.pay,
  );

  /// 由协议层条目构造。
  factory KuwoTrackInfo.fromSong(KwSong song) => KuwoTrackInfo(
    rid: song.rid,
    artistId: song.artistId,
    albumId: song.albumId,
    mInfo: song.mInfo,
    fileSize: kwSizeFromMInfo(song.mInfo),
    pay: song.pay,
  );

  Map<String, dynamic> toJson() => {
    'rid': rid,
    'artistId': artistId,
    'albumId': albumId,
    'mInfo': mInfo,
    'fileSize': fileSize,
    'pay': pay,
  };

  factory KuwoTrackInfo.fromJson(Map<String, dynamic> json) => KuwoTrackInfo(
    rid: json['rid']?.toString() ?? '',
    artistId: json['artistId']?.toString() ?? '',
    albumId: json['albumId']?.toString() ?? '',
    mInfo: json['mInfo']?.toString() ?? '',
    fileSize: (json['fileSize'] as num?)?.toInt(),
    pay: json['pay'] == true,
  );
}
