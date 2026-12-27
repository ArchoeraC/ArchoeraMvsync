// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// KW 登录：扫码（`i.kuwo.cn/qrlogin/*`）+ 账号密码 / 短信（`login_kw` /
/// `login_sms`）+ 自动续期（`auto_login`）+ 会话校验 + 虚拟用户 id。
///
/// 扫码链路是纯 HTTP GET、不打码；账号密码走 `?type=login&f=pc&q=`，明文
/// `字段=值` 先用 `kw@#d09b` 做 DES 加密。协议细节见 `docs/kuwo-source.md`。
library;

import '../core/config.dart';
import '../core/crypto.dart';
import '../core/request.dart';
import '../core/session.dart';
import '../../../l10n/l10n.dart' show currentL10n;

/// 扫码登录会话（token + 二维码图片字节）。
class KwQrSession {
  const KwQrSession({required this.token, required this.qrImage});

  /// 扫码 token（轮询凭据）。
  final String token;

  /// 二维码图片字节（服务端生成，直接交给图片控件）。
  final List<int> qrImage;
}

/// 扫码状态。
enum KwQrState {
  /// 等待扫码。
  waiting,

  /// 已扫码，等待手机确认。
  scanned,

  /// 已确认（携带账号信息）。
  confirmed,

  /// 用户取消 / 二维码过期。
  expired,
}

/// 扫码轮询结果。
class KwQrPoll {
  const KwQrPoll({
    required this.state,
    this.uid = '',
    this.sid = '',
    this.nickname = '',
    this.avatar,
  });

  final KwQrState state;
  final String uid;
  final String sid;
  final String nickname;
  final String? avatar;
}

/// 登录账号（会话 + 展示资料）。
class KwAccount {
  const KwAccount({
    required this.uid,
    required this.sid,
    this.nickname = '',
    this.avatar,
    this.vip = false,
  });

  final String uid;
  final String sid;
  final String nickname;
  final String? avatar;
  final bool vip;

  KwAccount copyWith({String? nickname, String? avatar, bool? vip}) =>
      KwAccount(
        uid: uid,
        sid: sid,
        nickname: nickname ?? this.nickname,
        avatar: avatar ?? this.avatar,
        vip: vip ?? this.vip,
      );
}

/// 宽松取整数（扫码接口字段可能是数字或字符串）。
int kwIntOf(Object? raw) {
  if (raw is num) return raw.toInt();
  return int.tryParse('${raw ?? ''}'.trim()) ?? 0;
}

// ── 扫码 ─────────────────────────────────────────────────────────────

/// 取扫码 token + 二维码图。
Future<KwQrSession> kwQrStart({String? devId}) async {
  final query = kwQueryOnly({
    'devId': devId ?? (kwDevId().isEmpty ? kwDeviceSx() : kwDevId()),
    'devName': 'PC',
    'src': 'mbox',
    'devResolution': '1024*768',
    'from': 'pc',
    'devType': 'PC',
  });
  final body = await kwGetJson(
    '$kwQrBase/qrlogin/token?$query',
    path: 'qr/token',
  );
  final token = (body['token'] ?? '').toString().trim();
  if (token.isEmpty) {
    throw KwApiException(currentL10n().kwErrQrTokenEmpty, path: 'qr/token');
  }
  final image = await kwHttpGetBytes(
    '$kwQrBase/qrlogin/qrcode/pc/$token',
    timeout: const Duration(seconds: 15),
  );
  return KwQrSession(token: token, qrImage: image);
}

/// 轮询扫码状态（依次检查登录结果 / 已扫码 / 已取消）。
Future<KwQrPoll> kwQrPoll(String token) async {
  final check = await kwGetJson(
    '$kwQrBase/qrlogin/check/$token',
    path: 'qr/check',
  );
  if (kwIntOf(check['ret']) == 0) {
    final uid = kwIntOf(check['uid']).toString();
    final sid = kwIntOf(check['sid']).toString();
    if (uid.isNotEmpty && uid != '0' && sid.isNotEmpty && sid != '0') {
      final info = check['userInfo'];
      var nickname = '';
      String? avatar;
      if (info is Map) {
        nickname = (info['nickName'] ?? info['name'] ?? '').toString();
        final pic = (info['pic'] ?? '').toString();
        avatar = pic.isEmpty ? null : pic;
      }
      return KwQrPoll(
        state: KwQrState.confirmed,
        uid: uid,
        sid: sid,
        nickname: nickname,
        avatar: avatar,
      );
    }
  }
  final scanned = await kwGetJson(
    '$kwQrBase/qrlogin/check/checkScan/$token',
    path: 'qr/checkScan',
  );
  if (kwIntOf(scanned['ret']) == 0 &&
      (scanned['token'] ?? '').toString() == token) {
    return const KwQrPoll(state: KwQrState.scanned);
  }
  final cancel = await kwGetJson(
    '$kwQrBase/qrlogin/check/checkCancel/$token',
    path: 'qr/checkCancel',
  );
  if (kwIntOf(cancel['ret']) == 0 &&
      (cancel['token'] ?? '').toString() == token) {
    return const KwQrPoll(state: KwQrState.expired);
  }
  return const KwQrPoll(state: KwQrState.waiting);
}

// ── 账号 / 短信 / 自动续期 ────────────────────────────────────────────

/// 登录参数公共尾部（设备身份 + 来源）。
String _loginTail() =>
    '&from=pc&dev_id=${kwDevId().isEmpty ? 0 : kwDevId()}'
    '&dev_name=酷我音乐PC端&version=$kwClientVersion&src=mbox&sx=${kwDeviceSx()}';

/// `q=` 加密参数（登录密钥）。
String _loginQuery(String plain) =>
    'type=login&f=pc&q=${Uri.encodeQueryComponent(kwEncodeParam(plain, kwLoginKey))}';

/// 解析登录响应（`result == "succ"` 视为成功）。
KwAccount? _parseLogin(Map<String, dynamic> body, {String? fallbackUid}) {
  final result = (body['result'] ?? '').toString();
  final uid = kwIntOf(body['uid']).toString();
  final sid = kwIntOf(body['sid']).toString();
  if (result != 'succ' || uid.isEmpty || sid.isEmpty) return null;
  final info = body['userInfo'];
  var nickname = '';
  String? avatar;
  var vip = false;
  if (info is Map) {
    nickname = (info['nickName'] ?? info['nickname'] ?? '').toString();
    final pic = (info['pic120'] ?? info['pic'] ?? '').toString();
    avatar = pic.isEmpty ? null : pic;
    vip = info['vip'] != null && kwIntOf(info['vip']) > 0;
  }
  return KwAccount(
    uid: uid == '0' ? (fallbackUid ?? uid) : uid,
    sid: sid,
    nickname: nickname,
    avatar: avatar,
    vip: vip,
  );
}

/// 账号密码登录（`loginType=1`；带图形验证码时传 [code]）。
Future<KwAccount> kwLoginPassword({
  required String username,
  required String password,
  String? code,
}) async {
  final plain =
      'username=$username&password=$password&loginType=1'
      '${code == null || code.isEmpty ? '' : '&code=$code'}'
      '${_loginTail()}';
  return _requestLogin(kwLoginUrl, plain, 'login/password');
}

/// 短信验证码登录。
Future<KwAccount> kwLoginSms({
  required String mobile,
  required String code,
}) async {
  final plain =
      'mobile=$mobile&code=$code'
      '&tm=${DateTime.now().millisecondsSinceEpoch ~/ 1000}'
      '${_loginTail()}';
  return _requestLogin(kwSmsLoginUrl, plain, 'login/sms');
}

/// 发送短信验证码（返回服务端提示文案；失败返回空串由引导文案兜底）。
Future<String> kwSendSmsCode(String mobile) async {
  final plain = 'mobile=$mobile&type=1${_loginTail()}';
  final body = await kwGetJson(
    '$kwSendSmsUrl?${_loginQuery(plain)}',
    path: 'login/send_sms',
  );
  final result = (body['result'] ?? '').toString();
  final msg = (body['msg'] ?? body['message'] ?? '').toString();
  if (result == 'succ' || msg.isNotEmpty) return msg;
  throw KwApiException(
    currentL10n().kwErrSmsSendFailed(result: result),
    path: 'login/send_sms',
  );
}

/// 自动登录（本地已有 uid/sid 时免密续期）。
Future<KwAccount?> kwAutoLogin({
  required String uid,
  required String sid,
}) async {
  final plain = 'uid=$uid&sid=$sid${_loginTail()}';
  final body = await kwGetJson(
    '$kwAutoLoginUrl?${_loginQuery(plain)}',
    path: 'login/auto_login',
  );
  return _parseLogin(body, fallbackUid: uid);
}

Future<KwAccount> _requestLogin(
  String baseUrl,
  String plain,
  String path,
) async {
  final body = await kwGetJson('$baseUrl?${_loginQuery(plain)}', path: path);
  final account = _parseLogin(body);
  if (account == null) {
    final l10n = currentL10n();
    final msg =
        (body['msg'] ?? body['message'] ?? body['result'] ?? l10n.commonUnknownError)
            .toString();
    throw KwApiException(l10n.loginFailedWithMsg(msg: msg), path: path);
  }
  return account;
}

/// 会话校验（`result == "ok"` 视为有效）。
Future<bool> kwSessionValid(String uid, String sid) async {
  try {
    final body = await kwGetJson(
      '$kwSessionValidateUrl&uid=$uid&sid=$sid',
      path: 'login/validate',
    );
    return (body['result'] ?? '').toString() == 'ok';
  } catch (_) {
    return false;
  }
}

/// 取虚拟用户 id（取流 `user` 参数；失败返回 null，调用方用设备串兜底）。
Future<({String uid, String sid})?> kwVirtualUser() async {
  try {
    final body = await kwGetJson(
      '$kwVirtualUserUrl?${_loginQuery(_loginTail())}',
      path: 'login/vuser',
    );
    final vuid = (body['viruid'] ?? body['vuid'] ?? '').toString().trim();
    final vsid = (body['virsid'] ?? body['vsid'] ?? '').toString().trim();
    if (vuid.isEmpty || vsid.isEmpty) return null;
    return (uid: vuid, sid: vsid);
  } catch (_) {
    return null;
  }
}

/// query 串（保留顺序，值百分号编码）。
String kwQueryOnly(Map<String, String> params) => params.entries
    .map(
      (e) =>
          '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
    )
    .join('&');
