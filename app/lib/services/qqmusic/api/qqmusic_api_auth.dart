// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../qqmusic_api.dart';

/// 登录资料、会话与扫码登录。
mixin _QqAuthMixin on _QqMusicApiBase {
  /// 启动恢复：从持久化 cookie 拉取昵称/头像/会员（失败静默）。
  /// 由 `AuthBootstrap` 在每次启动时显式调用一次（资料不持久化）。
  Future<void> loadProfileSilently() async {
    if (_profileLoading) return;
    _profileLoading = true;
    try {
      final p = await _fetchProfile();
      if (!identical(p, _profile)) {
        _profile = p;
        notifyListeners();
      }
    } catch (_) {
      // 启动静默：网络/风控失败保持访客态
    } finally {
      _profileLoading = false;
    }
  }

  /// 拉取当前登录资料；未登录返回 null。
  Future<QqMusicProfile?> _fetchProfile() async {
    if (!isLoggedIn) return null;
    try {
      final body = await qmCall('user_detail');
      if (body is! Map) return null;
      if (body['code'] != 200 || body['loggedIn'] != true) return null;
      final p = body['profile'];
      if (p is! Map) return null;
      return QqMusicProfile(
        userId: p['userId']?.toString() ?? uin,
        nickname: p['nickname']?.toString() ?? '',
        avatarUrl: p['avatarUrl']?.toString() ?? '',
        isVip: p['isVip'] == true,
        vipLevel: (p['vipLevel'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      return null;
    }
  }

  /// 登录成功 / 用户资料变更后刷新资料并通知 UI。
  Future<void> refreshProfile() async {
    final p = await _fetchProfile();
    _profile = p;
    notifyListeners();
  }

  /// 退出登录（清空持久化 cookie）。
  void logout() {
    qmClearQQMusicCookies();
    _profile = null;
    notifyListeners();
  }

  // ── QM 扫码登录 ──────────────────────────────────────────────────────

  /// 生成 QM 登录二维码。
  /// 返回 {key, content(data:image/...base64)}。
  Future<Map<String, dynamic>> qrKey() async {
    final l10n = currentL10n();
    final body = await qmCall('login_qr_key', {'type': 'qq'});
    if (body is! Map) throw QqApiException(l10n.qqErrQrFetchFailed);
    final code = body['code'];
    if (code != 200) {
      throw QqApiException(
        l10n.qqErrQrFetchFailedWith(msg: '${body['message'] ?? code}'),
      );
    }
    final key = body['key']?.toString() ?? '';
    final content = body['content']?.toString() ?? '';
    if (key.isEmpty || content.isEmpty) {
      throw QqApiException(l10n.qqErrQrBadContent);
    }
    return {'key': key, 'content': content, 'type': body['type'] ?? 'qq'};
  }

  /// 轮询 QM 扫码状态：0=过期/取消 1=等待 2=已扫码待确认 4=成功（cookie 已写入）。
  /// 返回 {status, nickname?, avatarUrl?}。
  Future<Map<String, dynamic>> qrCheck(String key) async {
    final body = await qmCall('login_qr_check', {'type': 'qq', 'key': key});
    if (body is! Map) throw QqApiException(currentL10n().qqErrQrCheckFailed);
    final status = (body['status'] as num?)?.toInt() ?? 1;
    return <String, dynamic>{
      'status': status,
      'nickname': body['nickname']?.toString(),
      'avatarUrl': body['avatarUrl']?.toString(),
    };
  }

  /// 登录成功后同步资料（登录弹窗调用）。
  Future<void> afterLogin() => refreshProfile();
}
