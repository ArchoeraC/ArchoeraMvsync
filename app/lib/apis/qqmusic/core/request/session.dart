// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../request.dart';

/// Session 字段（可能缺失则下次请求会自动补拿）
class QmSessionCache {
  String? uid;
  String? sid;
  String? userip;
  int expireAt = 0;
}

QmSessionCache _session = QmSessionCache();
Future<void>? _initPromise;

/// 客户端会话代际：cookie 变更（登录/登出）时 +1，使在途旧 session 失效。
int _sessionGeneration = 0;

/// 内存中的用户 cookie（null = 尚未从宿主 store 加载）。
Map<String, String>? _userCookies;

/// 读取内存或宿主存储中的 QM cookies。
///
/// **凭据库锁定期间读到的空值不缓存**：m2a 每次启动库必为锁定，若把空 cookie
/// 固化进 `_userCookies`，解锁后仍读到空 → QM 登录态永远恢复不了
/// （2026-10-14 实录，与 NetEase `_sessionCache` 同源）。解锁流程会调用
/// [qmReloadQQMusicCookies] 显式失效。
Map<String, String> qmGetQQMusicCookies() {
  if (_userCookies != null) return _userCookies!;
  final store = getRuntime().sessionStore;
  final loaded = Map<String, String>.of(store.get('qqmusic'));
  if (loaded.isNotEmpty || !store.isLocked) _userCookies = loaded;
  return loaded;
}

/// 丢弃 cookies 内存缓存（**解锁成功后调用**）：下次读取即从宿主存储重取。
void qmReloadQQMusicCookies() {
  _userCookies = null;
  qmReloadQQMusicDevice(); // 设备身份同样是进程级缓存，见 core/device.dart
  _invalidateSession();
}

/// 更新 QM cookies 并落盘（登录 / 凭据刷新成功后调用）。
void qmMergeQQMusicCookies(Map<String, String> cookies) {
  final current = qmGetQQMusicCookies();
  _userCookies = <String, String>{...current, ...cookies};
  getRuntime().sessionStore.save('qqmusic', _userCookies!);
  _invalidateSession();
}

/// 清空 QM cookies 登录态（登出）。
void qmClearQQMusicCookies() {
  _userCookies = <String, String>{};
  getRuntime().sessionStore.clear('qqmusic');
  _invalidateSession();
}

/// 提取当前登录 uin（纯数字形式；未登录返回 '0'）。
String qmGetQQMusicUin() {
  final cookies = qmGetQQMusicCookies();
  final raw =
      (cookies['qm_str_musicid'] ??
              cookies['uin'] ??
              cookies['wxuin'] ??
              cookies['p_uin'] ??
              '')
          .trim();
  return raw.startsWith('o') ? raw.substring(1) : (raw.isEmpty ? '0' : raw);
}

/// 当前登录类型：1=微信 / 2=QM。优先读 cookie，其次按 musickey 前缀推断。
int qmLoginType() {
  final cookies = qmGetQQMusicCookies();
  final raw = cookies['tmeLoginType'];
  if (raw != null && raw.isNotEmpty) {
    final v = int.tryParse(raw);
    if (v != null && (v == 1 || v == 2)) return v;
  }
  final musickey = cookies['qm_keyst'] ?? cookies['qqmusic_key'] ?? '';
  return musickey.startsWith('W_X') ? 1 : 2;
}

/// 当前是否有可用登录 key（影响 song_url / 会员接口行为）。
bool qmHasQQMusicLogin() {
  final cookies = qmGetQQMusicCookies();
  final uin = qmGetQQMusicUin();
  return uin != '0' &&
      (cookies['qm_keyst']?.isNotEmpty == true ||
          cookies['qqmusic_key']?.isNotEmpty == true ||
          cookies['pskey']?.isNotEmpty == true ||
          cookies['p_skey']?.isNotEmpty == true ||
          cookies['skey']?.isNotEmpty == true);
}

/// 使当前客户端会话失效，避免账号变化后继续复用旧会话。
void _invalidateSession() {
  _sessionGeneration++;
  _session = QmSessionCache();
}

/// 初始化 / 刷新 session（1h 过期）；并发安全：同一时刻只发一次。
Future<void> _ensureSession() {
  if (_session.uid != null &&
      _session.expireAt > DateTime.now().millisecondsSinceEpoch) {
    return Future.value();
  }
  final pending = _initPromise;
  if (pending != null) return pending;

  final p = () async {
    final generation = _sessionGeneration;
    try {
      final uin = qmGetQQMusicUin();
      final comm = <String, Object>{
        ...qmGetCommonParams(),
        if (uin.isNotEmpty && uin != '0') 'uin': uin,
      };
      final body = {
        'comm': comm,
        'request': {
          'module': 'music.getSession.session',
          'method': 'GetSession',
          'param': {'caller': 0, 'uid': uin, 'vkey': 0},
        },
      };
      final data = await qmPostRaw(body);
      if (generation != _sessionGeneration) return;
      final request = data['request'];
      final reqCode = request is Map ? request['code'] : 0;
      if (data['code'] == 0 && reqCode == 0) {
        final requestData = request is Map ? request['data'] : null;
        final info = requestData is Map
            ? (requestData['session'] as Map?) ?? const {}
            : const {};
        _session
          ..uid = info['uid'] as String?
          ..sid = info['sid'] as String?
          ..userip = info['userip'] as String?
          ..expireAt = DateTime.now().millisecondsSinceEpoch + qmSessionTtl;
      }
    } catch (_) {
      // session 失败不阻塞后续调用，大部分接口无 session 也能回结果
    } finally {
      _initPromise = null;
    }
  }();

  _initPromise = p;
  return p;
}

/// 调试用：取当前 session 快照。
Map<String, Object?> qmGetSession() => {
  'uid': _session.uid,
  'sid': _session.sid,
  'userip': _session.userip,
  'expireAt': _session.expireAt,
};
