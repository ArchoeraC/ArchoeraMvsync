// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../kuwo_api.dart';

/// 登录 / 会话（扫码 + 账号密码 + 短信 + 自动续期）。
///
/// 会话与设备身份都存在协议层的宿主运行时（`apis/runtime.dart` 注入的
/// sessionStore）：平台键 `kuwo`（登录态）与 `kuwo_device`（安装级设备号）。
/// 退出登录只清会话、保留设备——同安装换账号重登若变成新设备，会被服务端
/// 当设备农场（KG / QM 同款经验）。
mixin _KuwoAuthMixin on _KuwoApiBase {
  /// 是否已登录（uid + sid 均非空）。
  bool get isLoggedIn => kwLoggedIn;

  /// 当前登录 uid（未登录 → 空串）。
  String get uid => kwUid();

  /// 昵称（二维码登录回包里的 `userInfo.nickName`；账号密码登录同源）。
  ///
  /// 侧边 / 顶栏账号菜单据此展示；为空时调用方回退到 uid。
  String get nickname => (kwSession()['nickname'] ?? '').trim();

  /// 头像 URL（`userInfo.pic120` 优先）。
  String? get avatarUrl {
    final url = (kwSession()['avatar'] ?? '').trim();
    return url.isEmpty ? null : url;
  }

  /// 扫码登录：取 token + 二维码图片字节。
  ///
  /// 拿到 [KwQrSession] 后由 UI 展示二维码，再按 2s 间隔调 [qrPoll]。
  Future<KwQrSession> qrStart() => kwQrStart();

  /// 轮询扫码状态；[KwQrState.confirmed] 时已落盘会话并通知监听方。
  Future<KwQrPoll> qrPoll(String token) async {
    final poll = await kwQrPoll(token);
    if (poll.state == KwQrState.confirmed) {
      _persistAccount(
        poll.uid,
        poll.sid,
        nickname: poll.nickname,
        avatar: poll.avatar,
      );
    }
    return poll;
  }

  /// 账号密码登录（带图形验证码时传 [code]）。
  Future<KwAccount> loginPassword({
    required String username,
    required String password,
    String? code,
  }) async {
    final account = await kwLoginPassword(
      username: username,
      password: password,
      code: code,
    );
    _persistAccount(
      account.uid,
      account.sid,
      nickname: account.nickname,
      avatar: account.avatar,
    );
    return account;
  }

  /// 短信验证码登录。
  Future<KwAccount> loginSms({
    required String mobile,
    required String code,
  }) async {
    final account = await kwLoginSms(mobile: mobile, code: code);
    _persistAccount(
      account.uid,
      account.sid,
      nickname: account.nickname,
      avatar: account.avatar,
    );
    return account;
  }

  /// 发送短信验证码（返回服务端提示文案）。
  Future<String> sendSmsCode(String mobile) => kwSendSmsCode(mobile);

  /// 用本地 uid / sid 免密续期；失败返回 null（不自动登出，由调用方决定）。
  Future<KwAccount?> autoLogin() async {
    if (!kwLoggedIn) return null;
    final account = await kwAutoLogin(uid: kwUid(), sid: kwSid());
    if (account != null) _persistAccount(account.uid, account.sid);
    return account;
  }

  /// 退出登录（保留设备身份）。
  void logout() {
    kwClearSession();
    notifyListeners();
  }

  void _persistAccount(
    String uid,
    String sid, {
    String nickname = '',
    String? avatar,
  }) {
    if (uid.isEmpty || sid.isEmpty || uid == '0' || sid == '0') return;
    kwSaveSession({
      'uid': uid,
      'sid': sid,
      // 不改写已有昵称 / 头像：自动续期等路径拿不到资料时传空串。
      if (nickname.trim().isNotEmpty) 'nickname': nickname.trim(),
      if (avatar != null && avatar.trim().isNotEmpty) 'avatar': avatar.trim(),
    });
    notifyListeners();
  }
}
