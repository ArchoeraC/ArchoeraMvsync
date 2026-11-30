// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../subsonic_admin.dart';

/* ------------------------------- 用户 ------------------------------- */

/// [SubsonicAdmin] 的用户 / 权限方法组。
mixin _SubsonicAdminUsers on _SubsonicAdminBase {
  List<SubsonicUser> listUsers() {
    final rows = _db.select('SELECT * FROM subsonic_users ORDER BY created_at');
    return rows.map(_rowToUser).toList();
  }

  SubsonicUser? getUserByUsername(String username) {
    final rows = _db.select('SELECT * FROM subsonic_users WHERE username = ?', [
      username,
    ]);
    return rows.isEmpty ? null : _rowToUser(rows.first);
  }

  /// 创建用户（用户名唯一；密码写入 vault，user.db 密码列置空串占位）。
  /// vault 写入失败时抛异常，绝不回退明文落 user.db。
  Future<SubsonicUser> createUser({
    required String username,
    required String password,
    bool isAdmin = false,
  }) async {
    if (getUserByUsername(username) != null) {
      throw StateError('username already exists');
    }
    final user = SubsonicUser(
      id: _uuid(),
      username: username,
      password: password,
      isAdmin: isAdmin,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    // 凭据先入 vault（失败即抛，不落明文）；DB 写入失败则回滚 vault 条目，
    // 避免留下无 DB 行的孤儿凭据。
    await _store.write(username, password);
    try {
      _db.execute(
        'INSERT INTO subsonic_users (id, username, password_cipher, is_admin, created_at) '
        'VALUES (?, ?, ?, ?, ?)',
        [user.id, user.username, '', user.isAdmin ? 1 : 0, user.createdAt],
      );
    } catch (_) {
      try {
        await _store.remove(username);
      } catch (_) {}
      rethrow;
    }
    _passwords[username] = password;
    return user;
  }

  /// 更新用户（password/isAdmin 可选，空则不改）。
  /// 密码写入 vault（user.db 密码列保持空串）；vault 写入失败抛异常。
  Future<void> updateUser(String id, {String? password, bool? isAdmin}) async {
    final rows = _db.select(
      'SELECT username FROM subsonic_users WHERE id = ?',
      [id],
    );
    if (rows.isEmpty) throw StateError('user not found');
    final username = rows.first['username'] as String;
    final sets = <String>[];
    final params = <Object?>[];
    if (password != null && password.isNotEmpty) {
      await _store.write(username, password); // 失败抛异常，不落明文
      sets.add('password_cipher = ?');
      params.add('');
      _passwords[username] = password;
    }
    if (isAdmin != null) {
      sets.add('is_admin = ?');
      params.add(isAdmin ? 1 : 0);
    }
    if (sets.isEmpty) return;
    params.add(id);
    _db.execute(
      'UPDATE subsonic_users SET ${sets.join(', ')} WHERE id = ?',
      params,
    );
  }

  /// 删除用户（同时清理关联数据 + vault 凭据条目）。
  Future<void> deleteUser(String id) async {
    final rows = _db.select(
      'SELECT username FROM subsonic_users WHERE id = ?',
      [id],
    );
    final username = rows.isEmpty ? null : rows.first['username'] as String;
    _db.execute('BEGIN');
    try {
      _db.execute('DELETE FROM subsonic_starred WHERE user_id = ?', [id]);
      _db.execute(
        'DELETE FROM subsonic_playlist_entries WHERE playlist_id IN '
        '(SELECT id FROM subsonic_playlists WHERE user_id = ?)',
        [id],
      );
      _db.execute('DELETE FROM subsonic_playlists WHERE user_id = ?', [id]);
      _db.execute(
        'DELETE FROM subsonic_share_entries WHERE share_id IN '
        '(SELECT id FROM subsonic_shares WHERE user_id = ?)',
        [id],
      );
      _db.execute('DELETE FROM subsonic_shares WHERE user_id = ?', [id]);
      _db.execute('DELETE FROM subsonic_users WHERE id = ?', [id]);
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
    if (username != null) {
      _passwords.remove(username);
      // DB 行已删（列表不再加载该用户）；vault 残留条目无害，失败仅告警。
      try {
        await _store.remove(username);
      } catch (e) {
        stderr.writeln('[subsonic] 删除 vault 凭据失败（$username）：$e');
      }
    }
  }

  SubsonicUser _rowToUser(Row row) {
    final username = row['username'] as String;
    return SubsonicUser(
      id: row['id'] as String,
      username: username,
      // 密码来自 vault 写穿缓存（user.db 密码列仅为空串占位）
      password: _passwords[username] ?? '',
      isAdmin: (row['is_admin'] as int?) == 1,
      createdAt: (row['created_at'] as int?) ?? 0,
    );
  }
}
