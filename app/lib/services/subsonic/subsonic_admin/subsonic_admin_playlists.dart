// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../subsonic_admin.dart';

/* ------------------------------- 收藏 ------------------------------- */

/// [SubsonicAdmin] 的收藏（star）方法组。
mixin _SubsonicAdminStarred on _SubsonicAdminBase {
  void star(String userId, String targetId, SubsonicStarType type) {
    _db.execute(
      'INSERT OR IGNORE INTO subsonic_starred (user_id, target_id, target_type, starred_at) '
      'VALUES (?, ?, ?, ?)',
      [userId, targetId, type.name, DateTime.now().millisecondsSinceEpoch],
    );
  }

  void unstar(String userId, String targetId, SubsonicStarType type) {
    _db.execute(
      'DELETE FROM subsonic_starred WHERE user_id = ? AND target_id = ? AND target_type = ?',
      [userId, targetId, type.name],
    );
  }

  bool isStarred(String userId, String targetId, SubsonicStarType type) {
    final rows = _db.select(
      'SELECT 1 FROM subsonic_starred WHERE user_id = ? AND target_id = ? AND target_type = ?',
      [userId, targetId, type.name],
    );
    return rows.isNotEmpty;
  }

  /// 获取用户全部收藏 ID。
  ({List<String> tracks, List<String> albums, List<String> artists})
  getStarredIds(String userId) {
    final rows = _db.select(
      'SELECT target_id, target_type FROM subsonic_starred WHERE user_id = ?',
      [userId],
    );
    final tracks = <String>[];
    final albums = <String>[];
    final artists = <String>[];
    for (final r in rows) {
      switch (r['target_type'] as String) {
        case 'track':
          tracks.add(r['target_id'] as String);
        case 'album':
          albums.add(r['target_id'] as String);
        case 'artist':
          artists.add(r['target_id'] as String);
      }
    }
    return (tracks: tracks, albums: albums, artists: artists);
  }
}

/* ------------------------------ 播放列表 ----------------------------- */

/// [SubsonicAdmin] 的播放列表方法组。
mixin _SubsonicAdminPlaylists on _SubsonicAdminBase {
  List<SubsonicPlaylist> listPlaylists(String userId) {
    final rows = _db.select(
      'SELECT * FROM subsonic_playlists WHERE user_id = ? OR public = 1 '
      'ORDER BY updated_at DESC',
      [userId],
    );
    return rows.map(_rowToPlaylist).toList();
  }

  SubsonicPlaylist? getPlaylist(String id, String userId) {
    final rows = _db.select(
      'SELECT * FROM subsonic_playlists WHERE id = ? AND (user_id = ? OR public = 1)',
      [id, userId],
    );
    return rows.isEmpty ? null : _rowToPlaylist(rows.first);
  }

  SubsonicPlaylist createPlaylist(
    String userId,
    String name,
    List<String> trackIds, {
    String? comment,
    bool isPublic = false,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final pl = SubsonicPlaylist(
      id: _uuid(),
      userId: userId,
      name: name,
      comment: comment,
      public: isPublic,
      createdAt: now,
      updatedAt: now,
      trackIds: trackIds,
    );
    _db.execute('BEGIN');
    try {
      _db.execute(
        'INSERT INTO subsonic_playlists (id, user_id, name, comment, public, created_at, updated_at) '
        'VALUES (?, ?, ?, ?, ?, ?, ?)',
        [
          pl.id,
          pl.userId,
          pl.name,
          pl.comment,
          pl.public ? 1 : 0,
          pl.createdAt,
          pl.updatedAt,
        ],
      );
      for (var i = 0; i < pl.trackIds.length; i++) {
        _db.execute(
          'INSERT INTO subsonic_playlist_entries (playlist_id, track_id, position) VALUES (?, ?, ?)',
          [pl.id, pl.trackIds[i], i],
        );
      }
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
    return pl;
  }

  void updatePlaylist(
    String id,
    String userId, {
    String? name,
    String? comment,
    bool? isPublic,
    List<String>? trackIds,
  }) {
    final existing = getPlaylist(id, userId);
    if (existing == null) throw StateError('playlist not found');
    final now = DateTime.now().millisecondsSinceEpoch;
    _db.execute('BEGIN');
    try {
      final sets = <String>['updated_at = ?'];
      final params = <Object?>[now];
      if (name != null) {
        sets.add('name = ?');
        params.add(name);
      }
      if (comment != null) {
        sets.add('comment = ?');
        params.add(comment);
      }
      if (isPublic != null) {
        sets.add('public = ?');
        params.add(isPublic ? 1 : 0);
      }
      params.add(id);
      _db.execute(
        'UPDATE subsonic_playlists SET ${sets.join(', ')} WHERE id = ?',
        params,
      );
      if (trackIds != null) {
        _db.execute(
          'DELETE FROM subsonic_playlist_entries WHERE playlist_id = ?',
          [id],
        );
        for (var i = 0; i < trackIds.length; i++) {
          _db.execute(
            'INSERT INTO subsonic_playlist_entries (playlist_id, track_id, position) VALUES (?, ?, ?)',
            [id, trackIds[i], i],
          );
        }
      }
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  void deletePlaylist(String id, String userId) {
    _db.execute('BEGIN');
    try {
      _db.execute(
        'DELETE FROM subsonic_playlist_entries WHERE playlist_id = ?',
        [id],
      );
      _db.execute(
        'DELETE FROM subsonic_playlists WHERE id = ? AND user_id = ?',
        [id, userId],
      );
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  SubsonicPlaylist _rowToPlaylist(Row row) {
    final ids = _db.select(
      'SELECT track_id FROM subsonic_playlist_entries WHERE playlist_id = ? ORDER BY position',
      [row['id'] as String],
    );
    return SubsonicPlaylist(
      id: row['id'] as String,
      userId: row['user_id'] as String,
      name: row['name'] as String,
      comment: row['comment'] as String?,
      public: (row['public'] as int?) == 1,
      createdAt: (row['created_at'] as int?) ?? 0,
      updatedAt: (row['updated_at'] as int?) ?? 0,
      trackIds: ids.map((r) => r['track_id'] as String).toList(),
    );
  }
}
