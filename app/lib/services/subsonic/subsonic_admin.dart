// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Subsonic 服务端数据访问层（Dart 侧，sqlite3 直写用户库 user.db）。
///
/// SPlayer 的 tracks 表是扁平结构（album/artist 以 JSON 嵌在 track 行里），
/// 没有 Navidrome 那样的独立 album/artist 表。因此：
///   - track id   = tracks.id（原生）
///   - album id   = md5(album.name) 的 hex
///   - artist id  = md5(artist.name) 的 hex
/// 反查 album/artist 时遍历名称集合匹配 md5（曲库规模下可接受）。
///
/// 凭据（SEC-01）：用户密码不再以 user.db `password_cipher` 的字段级加密为
/// 唯一保护，而是经 [SubsonicCredentialStore] 统一存入凭据保险库（vault，
/// uid=`subsonic:<username>`）；user.db 该列只存空串占位。启动时把 vault 中
/// 的密码读入内存写穿缓存（同步 list/get 的数据源），并经
/// [SubsonicAdmin.pushCredentialsToServer] 注入 Go 服务端认证。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:sqlite3/sqlite3.dart';

import '../security/vault_process.dart';
import 'subsonic_controller.dart';

part 'subsonic_admin/subsonic_models.dart';
part 'subsonic_admin/subsonic_credentials.dart';
part 'subsonic_admin/subsonic_admin_users.dart';
part 'subsonic_admin/subsonic_admin_playlists.dart';
part 'subsonic_admin/subsonic_admin_shares.dart';

/// 计算 album/artist 稳定 ID（与 TS albumIdOf/artistIdOf 一致）。
String subsonicAlbumIdOf(String name) =>
    md5.convert(utf8.encode(name)).toString();
String subsonicArtistIdOf(String name) =>
    md5.convert(utf8.encode(name)).toString();

/// 推导独立用户库路径：与媒体库同目录的 user.db（与 Go 侧 DefaultUserDBPath 一致，
/// 避免依赖 path 包：仅按目录分割取文件名替换）。
String subsonicUserDbPath(String libraryDbPath) {
  final sep = libraryDbPath.contains('\\') ? '\\' : '/';
  final idx = libraryDbPath.lastIndexOf(sep);
  final dir = idx < 0 ? '.' : libraryDbPath.substring(0, idx + 1);
  return '${dir}user.db';
}

/// 生成 UUID（对齐 TS randomUUID）。
String _uuid() {
  final rng = Random.secure();
  final b = List<int>.generate(16, (_) => rng.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  String h(int i) => b[i].toRadixString(16).padLeft(2, '0');
  return '${h(0)}${h(1)}${h(2)}${h(3)}-${h(4)}${h(5)}-${h(6)}${h(7)}'
      '-${h(8)}${h(9)}-${h(10)}${h(11)}${h(12)}${h(13)}${h(14)}${h(15)}';
}

/* ------------------------------------------------------------------ */
/* 数据访问                                                            */
/* ------------------------------------------------------------------ */

/// [SubsonicAdmin] 的共享状态底座（私有，仅用于拆分 part 的 mixin 约束）。
class _SubsonicAdminBase {
  _SubsonicAdminBase(this._db, this._controller, this._store, this._passwords);

  final Database _db;
  final SubsonicController _controller;
  final SubsonicCredentialStore _store;

  /// 用户密码内存写穿缓存（username → 明文）：同步 list/get 的数据源，
  /// 亦为 [pushCredentialsToServer] 的注入来源。启动时从 vault 载入，
  /// 增删改时同步维护。
  final Map<String, String> _passwords;
}

/// Subsonic 服务端管理层（sqlite3 直写用户库）。
class SubsonicAdmin extends _SubsonicAdminBase
    with
        _SubsonicAdminCredentials,
        _SubsonicAdminUsers,
        _SubsonicAdminStarred,
        _SubsonicAdminPlaylists,
        _SubsonicAdminShares {
  SubsonicAdmin._(super._db, super._controller, super._store, super._passwords);

  /// 打开独立用户库（user.db）并绑定服务控制器。
  ///
  /// 用户库路径经 [subsonicUserDbPath] 从媒体库路径推导；subsonic_* 表由
  /// Dart 侧幂等 CREATE IF NOT EXISTS 兜底（Go 侧 EnsureTables 已建过一次）。
  ///
  /// [dataDir] 用于构造默认 vault 凭据存储；测试可经 [store] 注入内存实现。
  /// 启动流程（异步）：
  ///   1) 迁移旧 `password_cipher`（`enc:v1:` 解密 / 历史明文原样）入 vault，
  ///      成功才把该列置空串（幂等、可重入）；
  ///   2) 从 vault 读回全部用户密码，填充内存写穿缓存；
  ///   3) 返回已绑定的管理实例（注入服务端由调用方经
  ///      [pushCredentialsToServer] 显式触发）。
  static Future<SubsonicAdmin> open(
    SubsonicController controller,
    String userDbPath, {
    required String dataDir,
    SubsonicCredentialStore? store,
  }) async {
    final db = sqlite3.open(userDbPath);
    _ensureTables(db);
    final admin = SubsonicAdmin._(
      db,
      controller,
      store ?? VaultSubsonicCredentialStore(dataDir),
      <String, String>{},
    );
    await admin._migrateLegacyPasswords();
    await admin._loadPasswords();
    return admin;
  }

  static void _ensureTables(Database db) {
    db.execute('''
      CREATE TABLE IF NOT EXISTS subsonic_users (
        id TEXT PRIMARY KEY,
        username TEXT NOT NULL UNIQUE,
        password_cipher TEXT NOT NULL,
        is_admin INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS subsonic_starred (
        user_id TEXT NOT NULL,
        target_id TEXT NOT NULL,
        target_type TEXT NOT NULL,
        starred_at INTEGER NOT NULL,
        PRIMARY KEY (user_id, target_id, target_type)
      );
      CREATE TABLE IF NOT EXISTS subsonic_playlists (
        id TEXT PRIMARY KEY,
        user_id TEXT NOT NULL,
        name TEXT NOT NULL,
        comment TEXT,
        public INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS subsonic_playlist_entries (
        playlist_id TEXT NOT NULL,
        track_id TEXT NOT NULL,
        position INTEGER NOT NULL,
        PRIMARY KEY (playlist_id, position)
      );
      CREATE TABLE IF NOT EXISTS subsonic_shares (
        id TEXT PRIMARY KEY,
        user_id TEXT NOT NULL,
        name TEXT NOT NULL,
        description TEXT,
        url TEXT NOT NULL,
        expires_at INTEGER,
        created_at INTEGER NOT NULL,
        visit_count INTEGER NOT NULL DEFAULT 0
      );
      CREATE TABLE IF NOT EXISTS subsonic_share_entries (
        share_id TEXT NOT NULL,
        track_id TEXT NOT NULL,
        PRIMARY KEY (share_id, track_id)
      );
    ''');
  }

  void close() => _db.close();
}
