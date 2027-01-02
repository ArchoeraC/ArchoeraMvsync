// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../kugou_api.dart';

/// 登录会话、SSA 风控验证与扫码/密码/验证码登录。
mixin _KugouAuthMixin on _KugouApiBase {
  /// 保存登录会话（扫码成功后调用；落盘到宿主会话存储，重启保留）。
  void saveSession(String token, String userid, {String? nickname}) {
    session = KugouSession(token: token, userid: userid, nickname: nickname);
    _likeListId = null;
    _likeGid = null;
    getRuntime().sessionStore.save(_kugouSessionPlatform, session!.toJson());
    notifyListeners();
  }

  /// 拉取用户详情并更新会话（user_detail：nickname / avatarUrl）。
  /// 登录后或启动恢复会话后调用；失败静默（头像回退昵称首字）。
  Future<void> refreshUserInfo() async {
    final current = session;
    if (current == null) return;
    try {
      final info = await kgGetMyInfo(
        token: current.token,
        userid: current.userid,
        dfid: await _getDfid(),
        mid: _device.mid,
      );
      final pic = info['pic']?.toString();
      final nick = info['nickname']?.toString();
      if ((pic == null || pic.isEmpty) && (nick == null || nick.isEmpty)) {
        return; // 无有效更新
      }
      session = KugouSession(
        token: current.token,
        userid: current.userid,
        nickname: nick == null || nick.isEmpty ? current.nickname : nick,
        avatarUrl: pic == null || pic.isEmpty ? current.avatarUrl : pic,
      );
      getRuntime().sessionStore.save(_kugouSessionPlatform, session!.toJson());
      notifyListeners();
    } catch (_) {
      // 头像获取失败不影响播放功能，静默
    }
  }

  /// 清除登录会话。
  void clearSession() {
    final uid = session?.userid;
    session = null;
    _likeListId = null;
    _likeGid = null;
    getRuntime().sessionStore.clear(_kugouSessionPlatform);
    // 清空该用户「我喜欢」磁盘缓存（后台 isolate），避免「内存失效但
    // 数据库残留」——旧缓存若不清，重登后读到的还是前账号/过期数据。
    if (uid != null && uid.isNotEmpty) {
      unawaited(LikedCacheStore.shared.invalidate('kugou', uid));
    }
    notifyListeners();
  }

  // ─── SSA 安全验证 ─────────────────────────────────────────────────

  /// 获取验证信息（不弹窗；供 UI 处理器调用）。
  Future<KgVerifyInfo> getRiskVerifyInfo(String eventId) async {
    final data = await kgGetVerifyInfo(
      eventId,
      dfid: await _safeDfid(),
      mid: _device.mid,
      token: session?.token,
      userid: session?.userid,
    );
    return KgVerifyInfo(
      eventId: eventId,
      vType: (data['v_type'] as num?)?.toInt() ?? 23,
      txAppId: data['txappid']?.toString() ?? '',
      raw: data,
    );
  }

  /// 提交短信/腾讯验证码；返回是否通过。
  ///
  /// 腾讯 TCaptcha 的 `verifyCode` 形如 `KGCodeTX|{...}`；短信验证码直接传
  /// 数字串。`sid/edt` 每次现场生成（含当前设备身份）。
  Future<bool> submitRiskVerify(
    KgVerifyInfo info, {
    required String verifyCode,
  }) async {
    final dfid = await _safeDfid();
    final sidEdt = kgGenerateSidEdt(
      mid: _device.mid,
      userid: session?.userid ?? '0',
      dfid: dfid,
      webgl: _device.webgl,
    );
    final resp = await kgVerifyUserInfo(
      eventId: info.eventId,
      vType: info.vType,
      sid: sidEdt.sid,
      edt: sidEdt.edt,
      verifyCode: verifyCode,
      dfid: dfid,
      mid: _device.mid,
      token: session?.token,
      userid: session?.userid,
    );
    return (resp['status'] as num?)?.toInt() == 1;
  }

  /// 遇到 SSA 时调用 UI 处理器并只重试一次原请求。
  ///
  /// 二次仍被拦截 / 用户取消 / 当前平台无法验证时，抛
  /// [KgRiskVerifyRequiredException]（message 可直接展示给用户）。
  Future<T> _withRiskVerify<T>(Future<T> Function() run) async {
    try {
      return await run();
    } on KgRiskVerifyException catch (e) {
      final l10n = currentL10n();
      final handler = riskVerifyHandler;
      if (handler == null) {
        throw KgRiskVerifyRequiredException(l10n.kgErrRiskVerifyLater);
      }

      final KgVerifyInfo info;
      try {
        info = await getRiskVerifyInfo(e.eventId);
      } catch (_) {
        throw KgRiskVerifyRequiredException(l10n.kgErrRiskVerifyInfoFailed);
      }
      final outcome = await _runRiskVerify(info);
      switch (outcome) {
        case KgRiskVerifyOutcome.verified:
          break;
        case KgRiskVerifyOutcome.cancelled:
          throw KgRiskVerifyRequiredException(l10n.kgErrRiskVerifyCancelled);
        case KgRiskVerifyOutcome.unsupported:
          throw KgRiskVerifyRequiredException(
            info.isTencentCaptcha
                ? l10n.kgErrRiskVerifyCaptcha
                : l10n.kgErrRiskVerifyType(type: '${info.vType}'),
          );
        case KgRiskVerifyOutcome.failed:
          throw KgRiskVerifyRequiredException(l10n.kgErrRiskVerifyFailed);
      }

      try {
        return await run();
      } on KgRiskVerifyException {
        // 验证通过但原请求仍被拦截：通常需要官方客户端完成后续验证。
        throw KgRiskVerifyRequiredException(l10n.kgErrRiskVerifyStillBlocked);
      }
    }
  }

  Future<KgRiskVerifyOutcome> _runRiskVerify(KgVerifyInfo info) async {
    // 串行化：同一时刻只允许一个验证弹窗；后到请求等前一个完成后再弹。
    final previous = _verifyLock;
    final done = Completer<void>();
    _verifyLock = done.future;
    await previous;
    try {
      return await riskVerifyHandler!(info);
    } catch (_) {
      return KgRiskVerifyOutcome.failed;
    } finally {
      done.complete();
    }
  }

  // ─── 扫码登录 ─────────────────────────────────────────────────────

  /// 生成登录二维码 key（UI 用它拼 `$kgQrLoginPage?qrcode=$key` 出图）。
  Future<String> qrKey() => _withRiskVerify(() => kgQrKey(mid: _device.mid));

  /// 轮询扫码状态。返回 {status, token, userid, nickname}：
  /// 0=过期 / 1=等待 / 2=待确认 / 4=成功（成功后调用 [saveSession]）。
  Future<Map<String, dynamic>> qrCheck(String key) =>
      _withRiskVerify(() => kgQrCheck(key, mid: _device.mid, dev: _device.dev));

  /// 账号密码登录（v9/login_by_pwd）；成功后写入会话并拉取资料。
  Future<void> loginByPwd({
    required String username,
    required String password,
  }) async {
    final dfid = await _safeDfid();
    final resp = await _withRiskVerify(
      () => kgLoginByPwd(
        username: username,
        password: password,
        mid: _device.mid,
        dfid: dfid,
        dev: _device.dev,
      ),
    );
    await _applyLogin(resp);
  }

  /// 发送手机短信验证码（v7/send_mobile_code）。
  Future<void> captchaSent({required String mobile}) async {
    final dfid = await _safeDfid();
    await _withRiskVerify(
      () => kgCaptchaSent(mobile: mobile, mid: _device.mid, dfid: dfid),
    );
  }

  /// 手机验证码登录（v7/login_by_verifycode）；成功后写入会话并拉取资料。
  Future<void> loginByVerifyCode({
    required String mobile,
    required String code,
  }) async {
    final dfid = await _safeDfid();
    final resp = await _withRiskVerify(
      () => kgLoginByVerifyCode(
        mobile: mobile,
        code: code,
        mid: _device.mid,
        guid: _device.guid,
        mac: _device.mac,
        dev: _device.dev,
        dfid: dfid,
      ),
    );
    await _applyLogin(resp);
  }

  Future<void> _applyLogin(Map<String, dynamic> resp) async {
    final data = resp['data'];
    final map = data is Map ? data.cast<String, dynamic>() : const {};
    final token = map['token']?.toString() ?? '';
    final userid = map['userid']?.toString() ?? '';
    if (token.isEmpty || userid.isEmpty) {
      throw KgApiException(currentL10n().loginKugouResponseMissingToken);
    }
    saveSession(token, userid, nickname: map['nickname']?.toString());
    await refreshUserInfo();
  }
}
