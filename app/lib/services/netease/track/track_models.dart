// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../track.dart';

/// 封面 URL 拼尺寸（对齐 withPicSize：缺省 300 边长）。
String withPicSize(String? url, [int size = 300]) {
  if (url == null || url.isEmpty) return '';
  if (url.contains('?param=')) return url;
  // 已带其它查询参数 → 不再追加，避免出现第二个 `?`
  // 造成畸形 URL。
  if (url.contains('?')) return url;
  return '$url?param=${size}y$size';
}

/// KG `singername`（"A、B"）→ 歌手列表。
List<TrackArtist> kugouArtists(String? raw) {
  if (raw == null || raw.isEmpty) return const [];
  final names = kgDecodeName(raw)
      .split(RegExp(r'、|,|;|/'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty);
  return names.map((n) => TrackArtist(name: n)).toList();
}

/// 歌手。
class TrackArtist {
  const TrackArtist({this.id, required this.name});

  final String? id;
  final String name;

  factory TrackArtist.fromNetease(Map<String, dynamic> json) => TrackArtist(
    id: json['id']?.toString(),
    name: json['name']?.toString() ?? '',
  );

  Map<String, dynamic> toJson() => {'id': id, 'name': name};

  factory TrackArtist.fromJson(Map<String, dynamic> json) => TrackArtist(
    id: json['id']?.toString(),
    name: json['name']?.toString() ?? '',
  );
}

/// 专辑。
class TrackAlbum {
  const TrackAlbum({this.id, required this.name, this.cover});

  final String? id;
  final String name;
  final String? cover;

  factory TrackAlbum.fromNetease(Map<String, dynamic> json) {
    final name = json['name']?.toString() ?? '';
    return TrackAlbum(
      id: json['id']?.toString(),
      name: name,
      cover: name.isEmpty ? null : withPicSize(json['picUrl']?.toString()),
    );
  }

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'cover': cover};

  factory TrackAlbum.fromJson(Map<String, dynamic> json) => TrackAlbum(
    id: json['id']?.toString(),
    name: json['name']?.toString() ?? '',
    cover: json['cover']?.toString(),
  );
}

/// 歌单（netease playlist → PlaylistItem）。
class PlaylistItem {
  const PlaylistItem({
    required this.id,
    required this.name,
    this.cover,
    this.trackCount = 0,
    this.owner,
    this.subscribed = false,
    this.description,
  });

  final String id;
  final String name;
  final String? cover;
  final int trackCount;
  final String? owner;

  /// 是否已收藏（user_playlist 的 subscribed 字段）。
  final bool subscribed;

  /// 歌单简介（user_playlist 的 description；编辑歌单时预填）。
  final String? description;

  factory PlaylistItem.fromNetease(Map<String, dynamic> json) => PlaylistItem(
    id: json['id'].toString(),
    name: json['name']?.toString() ?? '',
    cover: withPicSize(json['coverImgUrl']?.toString()),
    trackCount: json['trackCount'] ?? 0,
    owner: json['creator']?['nickname']?.toString(),
    subscribed: json['subscribed'] == true,
    description: json['description']?.toString(),
  );
}
