// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../subsonic_admin.dart';

/* ------------------------------------------------------------------ */
/* 凭据存储（vault / 可注入内存实现）                                    */
/* ------------------------------------------------------------------ */

/// Subsonic 用户密码的持久化存储抽象。
///
/// 默认实现 [VaultSubsonicCredentialStore] 走凭据保险库（vault）；测试/冒烟
/// 可注入 [InMemorySubsonicCredentialStore]。写入失败必须抛异常，调用方
/// （[SubsonicAdmin]）据此拒绝继续，绝不静默降级为明文落 user.db。
abstract class SubsonicCredentialStore {
  /// 读取用户名对应密码明文；无条目返回 null。
  Future<String?> read(String username);

  /// 写入/覆盖用户名对应密码明文。
  Future<void> write(String username, String password);

  /// 删除用户名对应凭据（幂等）。
  Future<void> remove(String username);
}

/// 默认凭据存储：经凭据保险库（vault）加密持久化。
///
/// uid = `subsonic:<username>`；负载为 `jsonEncode({'password': ...})`
/// 的明文（vault 自身再加密；此处仅做结构化编码）。
class VaultSubsonicCredentialStore implements SubsonicCredentialStore {
  VaultSubsonicCredentialStore(this.dataDir);

  /// 数据目录（与 vault 的 `vault.auth` / `secret.key` 同目录）。
  final String dataDir;

  /// vault 条目前缀：`subsonic:<username>`。
  static const String uidPrefix = 'subsonic:';

  static String uidFor(String username) => '$uidPrefix$username';

  @override
  Future<String?> read(String username) async {
    final raw = await VaultProcess.get(dataDir, uidFor(username));
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(utf8.decode(base64Decode(raw)));
      if (decoded is Map && decoded['password'] != null) {
        return decoded['password'].toString();
      }
    } catch (_) {
      // 非本存储格式（损坏/异源）：视为无凭据
    }
    return null;
  }

  @override
  Future<void> write(String username, String password) {
    return VaultProcess.set(
      dataDir,
      uidFor(username),
      jsonEncode({'password': password}),
    );
  }

  @override
  Future<void> remove(String username) {
    return VaultProcess.delete(dataDir, uidFor(username));
  }
}

/// 内存凭据存储（测试/冒烟专用；不持久化，进程退出即失）。
class InMemorySubsonicCredentialStore implements SubsonicCredentialStore {
  InMemorySubsonicCredentialStore([Map<String, String>? seed])
    : _data = {...?seed};

  final Map<String, String> _data;

  @override
  Future<String?> read(String username) async => _data[username];

  @override
  Future<void> write(String username, String password) async {
    _data[username] = password;
  }

  @override
  Future<void> remove(String username) async {
    _data.remove(username);
  }
}

/* --------------------------- 凭据（vault）--------------------------- */

/// [SubsonicAdmin] 的凭据迁移 / 载入 / 服务端注入方法组。
mixin _SubsonicAdminCredentials on _SubsonicAdminBase {
  /// 一次性、幂等地把旧 `password_cipher` 迁入 vault：
  ///   - `enc:v1:` 前缀 → [SubsonicController.decrypt] 解出明文；
  ///   - 其它非空值 → 视为历史 fail-open 遗留的明文，原样迁移。
  /// 写入 vault 成功后才把该列置空串；解密/写入失败则保留原密文（不丢数据、
  /// 不降级明文），下次 [open] 重试。**不删除 dataDir/secret.key**——vault
  /// 文件模式亦使用该文件，仅停止以其承载本密钥体系。
  Future<void> _migrateLegacyPasswords() async {
    final rows = _db.select(
      'SELECT id, username, password_cipher FROM subsonic_users',
    );
    for (final row in rows) {
      final cipher = row['password_cipher'] as String?;
      if (cipher == null || cipher.isEmpty) continue;
      final id = row['id'] as String;
      final username = row['username'] as String;
      final String plain;
      if (cipher.startsWith('enc:v1:')) {
        final decrypted = _controller.decrypt(cipher);
        if (decrypted == null) {
          stderr.writeln('[subsonic] 旧密码密文解密失败，保留原密文待重试：$username');
          continue;
        }
        plain = decrypted;
      } else {
        plain = cipher;
      }
      try {
        await _store.write(username, plain);
      } catch (e) {
        stderr.writeln(
          '[subsonic] 旧密码迁移入 vault 失败，保留原密文待重试：'
          '$username（$e）',
        );
        continue;
      }
      _db.execute(
        'UPDATE subsonic_users SET password_cipher = ? WHERE id = ?',
        ['', id],
      );
    }
  }

  /// 从 vault 读回全部用户密码，填充内存写穿缓存（同步 list/get 数据源）。
  Future<void> _loadPasswords() async {
    final rows = _db.select('SELECT username FROM subsonic_users');
    for (final row in rows) {
      final username = row['username'] as String;
      try {
        final pw = await _store.read(username);
        if (pw != null) _passwords[username] = pw;
      } catch (e) {
        stderr.writeln('[subsonic] 读取 vault 凭据失败（$username）：$e');
      }
    }
  }

  /// 把「user.db 全部用户 + vault 解出的密码」注入 Go 服务端认证表。
  /// 返回是否注入成功（失败时应提示凭据不可用，不得继续以空密码认证）。
  bool pushCredentialsToServer() {
    return _controller.setCredentials(Map.of(_passwords));
  }
}
