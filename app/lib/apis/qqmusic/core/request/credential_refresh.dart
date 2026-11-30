// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../request.dart';

/// 刷新 QM 凭据（并发安全：同一时刻只发一次实际刷新）。
///
/// 对齐上游 `refreshQMCredential`：musickey 过期后 LoginServer.Login
/// (loginMode=2) 会下发新 key，写回 cookie 后重试原请求。
Future<bool>? _refreshPromise;
Future<bool> refreshQMCredential() {
  final pending = _refreshPromise;
  if (pending != null) return pending;
  final p = _performRefreshCredential();
  _refreshPromise = p;
  p.whenComplete(() {
    if (identical(_refreshPromise, p)) _refreshPromise = null;
  });
  return p;
}

Future<bool> _performRefreshCredential() async {
  final cookies = qmGetQQMusicCookies();
  final uin = qmGetQQMusicUin();
  final musickey = cookies['qm_keyst'] ?? cookies['qqmusic_key'] ?? '';
  if (uin.isEmpty || uin == '0' || musickey.isEmpty) return false;

  final loginType = qmLoginType();
  final refreshKey = cookies['qm_refresh_key'] ?? '';

  final Map<String, dynamic> param;
  if (loginType == 1) {
    param = {
      'openid': cookies['wxopenid'] ?? cookies['psrf_qqopenid'] ?? '',
      'refresh_token':
          cookies['wxrefresh_token'] ?? cookies['psrf_qqrefresh_token'] ?? '',
      'str_musicid': cookies['qm_str_musicid'] ?? uin,
      'musickey': musickey,
      'unionid': cookies['psrf_qqunionid'] ?? '',
      'refresh_key': refreshKey,
      'loginMode': 2,
    };
  } else {
    param = {
      'openid': cookies['psrf_qqopenid'] ?? cookies['wxopenid'] ?? '',
      'access_token': cookies['psrf_qqaccess_token'] ?? '',
      'refresh_token':
          cookies['psrf_qqrefresh_token'] ?? cookies['wxrefresh_token'] ?? '',
      'expired_in':
          int.tryParse(cookies['psrf_access_token_expiresAt'] ?? '') ?? 0,
      'musicid': int.tryParse(uin) ?? 0,
      'musickey': musickey,
      'refresh_key': refreshKey,
      'loginMode': 2,
    };
  }

  try {
    // 直连而不走 qmRequest：避免业务码非零时的无意义重试。
    final resp = await qmPostRaw({
      'comm': {
        ...qmGetCommonParams(),
        if (uin != '0') ...{'uin': uin, 'qq': uin},
        'authst': musickey,
        'tmeLoginType': loginType,
      },
      'request': {
        'module': 'music.login.LoginServer',
        'method': 'Login',
        'param': param,
      },
    });
    final inner = resp['request'];
    final innerCode = inner is Map ? _codeOf(inner['code']) : 0;
    if (_codeOf(resp['code']) != 0 || innerCode != 0) return false;
    final data = inner is Map ? inner['data'] : null;
    if (data is! Map) return false;
    final newKey = data['musickey'];
    if (newKey is! String || newKey.isEmpty) return false;

    final refreshed = <String, String>{
      'qm_keyst': newKey,
      'qqmusic_key': newKey,
      'tmeLoginType': '${data['loginType'] ?? loginType}',
    };
    final strMusicId = data['str_musicid'] ?? data['musicid'];
    if (strMusicId != null) {
      final mid = '$strMusicId'.replaceFirst(RegExp(r'^o'), '');
      refreshed['qm_str_musicid'] = mid;
      refreshed['uin'] = mid;
      if (loginType == 1) refreshed['wxuin'] = mid;
    }
    void put(String src, String dest) {
      final v = data[src];
      if (v != null && '$v'.isNotEmpty) refreshed[dest] = '$v';
    }

    put('encryptUin', 'euin');
    if (data['openid'] != null) {
      refreshed[loginType == 1 ? 'wxopenid' : 'psrf_qqopenid'] =
          '${data['openid']}';
    }
    put('unionid', 'psrf_qqunionid');
    if (data['refresh_token'] != null) {
      refreshed[loginType == 1 ? 'wxrefresh_token' : 'psrf_qqrefresh_token'] =
          '${data['refresh_token']}';
    }
    put('access_token', 'psrf_qqaccess_token');
    put('expired_at', 'psrf_access_token_expiresAt');
    put('musickeyCreateTime', 'psrf_musickey_createtime');
    put('refresh_key', 'qm_refresh_key');

    qmMergeQQMusicCookies(refreshed);
    return true;
  } catch (_) {
    return false;
  }
}
