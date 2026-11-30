// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../subsonic_admin.dart';

/* ------------------------------- 分享 ------------------------------- */

/// [SubsonicAdmin] 的分享（share）方法组。
mixin _SubsonicAdminShares on _SubsonicAdminBase {
  List<SubsonicShare> listShares(String userId) {
    final rows = _db.select(
      'SELECT * FROM subsonic_shares WHERE user_id = ? ORDER BY created_at DESC',
      [userId],
    );
    return rows.map(_rowToShare).toList();
  }

  SubsonicShare? getShare(String id) {
    final rows = _db.select('SELECT * FROM subsonic_shares WHERE id = ?', [id]);
    return rows.isEmpty ? null : _rowToShare(rows.first);
  }

  SubsonicShare createShare(
    String userId,
    String name,
    List<String> trackIds, {
    String? description,
    int? expiresAt,
    String baseUrl = '',
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = _uuid();
    final share = SubsonicShare(
      id: id,
      userId: userId,
      name: name,
      description: description,
      url: '$baseUrl/ext/share/$id',
      expiresAt: expiresAt,
      createdAt: now,
      visitCount: 0,
      trackIds: trackIds,
    );
    _db.execute('BEGIN');
    try {
      _db.execute(
        'INSERT INTO subsonic_shares (id, user_id, name, description, url, expires_at, created_at, visit_count) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
        [
          share.id,
          share.userId,
          share.name,
          share.description,
          share.url,
          share.expiresAt,
          share.createdAt,
          0,
        ],
      );
      for (final tid in share.trackIds) {
        _db.execute(
          'INSERT INTO subsonic_share_entries (share_id, track_id) VALUES (?, ?)',
          [share.id, tid],
        );
      }
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
    return share;
  }

  void updateShare(
    String id,
    String userId, {
    String? description,
    int? expiresAt,
    bool clearExpiresAt = false,
  }) {
    final sets = <String>[];
    final params = <Object?>[];
    if (description != null) {
      sets.add('description = ?');
      params.add(description);
    }
    if (clearExpiresAt || expiresAt != null) {
      sets.add('expires_at = ?');
      params.add(expiresAt);
    }
    if (sets.isEmpty) return;
    params.add(id);
    params.add(userId);
    _db.execute(
      'UPDATE subsonic_shares SET ${sets.join(', ')} WHERE id = ? AND user_id = ?',
      params,
    );
  }

  void deleteShare(String id, String userId) {
    _db.execute('BEGIN');
    try {
      _db.execute('DELETE FROM subsonic_share_entries WHERE share_id = ?', [
        id,
      ]);
      _db.execute('DELETE FROM subsonic_shares WHERE id = ? AND user_id = ?', [
        id,
        userId,
      ]);
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  void incrementShareVisit(String id) {
    _db.execute(
      'UPDATE subsonic_shares SET visit_count = visit_count + 1 WHERE id = ?',
      [id],
    );
  }

  SubsonicShare _rowToShare(Row row) {
    final ids = _db.select(
      'SELECT track_id FROM subsonic_share_entries WHERE share_id = ?',
      [row['id'] as String],
    );
    return SubsonicShare(
      id: row['id'] as String,
      userId: row['user_id'] as String,
      name: row['name'] as String,
      description: row['description'] as String?,
      url: row['url'] as String,
      expiresAt: row['expires_at'] as int?,
      createdAt: (row['created_at'] as int?) ?? 0,
      visitCount: (row['visit_count'] as int?) ?? 0,
      trackIds: ids.map((r) => r['track_id'] as String).toList(),
    );
  }
}
