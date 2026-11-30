// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../subsonic_admin.dart';

/* ------------------------------------------------------------------ */
/* 模型                                                                */
/* ------------------------------------------------------------------ */

class SubsonicUser {
  SubsonicUser({
    required this.id,
    required this.username,
    required this.password,
    required this.isAdmin,
    required this.createdAt,
  });
  final String id;
  final String username;
  final String password; // 明文（仅运行时；持久化于 vault，user.db 不落密文）
  final bool isAdmin;
  final int createdAt;
}

class SubsonicPlaylist {
  SubsonicPlaylist({
    required this.id,
    required this.userId,
    required this.name,
    this.comment,
    this.public = false,
    required this.createdAt,
    required this.updatedAt,
    required this.trackIds,
  });
  final String id;
  final String userId;
  final String name;
  final String? comment;
  final bool public;
  final int createdAt;
  final int updatedAt;
  final List<String> trackIds;
}

class SubsonicShare {
  SubsonicShare({
    required this.id,
    required this.userId,
    required this.name,
    this.description,
    required this.url,
    this.expiresAt,
    required this.createdAt,
    required this.visitCount,
    required this.trackIds,
  });
  final String id;
  final String userId;
  final String name;
  final String? description;
  final String url;
  final int? expiresAt;
  final int createdAt;
  final int visitCount;
  final List<String> trackIds;
}

/// 收藏目标类型。
enum SubsonicStarType { track, album, artist }
