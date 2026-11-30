// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../kugou_request.dart';

/// register_dev 的设备信息（对齐 module/register_dev.js 默认值）
const _kgDevice = <String, dynamic>{
  'availableRamSize': 4983533568,
  'availableRomSize': 48114719,
  'availableSDSize': 48114717,
  'basebandVer': '',
  'batteryLevel': 100,
  'batteryStatus': 3,
  'brand': 'Redmi',
  'buildSerial': 'unknown',
  'device': 'marble',
  'imei': 'unknown',
  'imsi': '',
  'manufacturer': 'Xiaomi',
  'uuid': 'unknown',
  'accelerometer': false,
  'accelerometerValue': '',
  'gravity': false,
  'gravityValue': '',
  'gyroscope': false,
  'gyroscopeValue': '',
  'light': false,
  'lightValue': '',
  'magnetic': false,
  'magneticValue': '',
  'orientation': false,
  'orientationValue': '',
  'pressure': false,
  'pressureValue': '',
  'step_counter': false,
  'step_counterValue': '',
  'temperature': false,
  'temperatureValue': '',
};

/// 注册设备 → 返回 (dfid)。dfid 用于后续 /v5/url 等请求。
///
/// 对齐 KuGouMusicApi：POST userservice.kugou.com/risk/v3/r_register_dev，
/// AES-CBC 加密设备信息 + RSA-PKCS1 加密 {aes, uid, token}，android 签名。
/// 采用概念版 lite 平台（appid 3116/clientver 11440/lite 盐/lite 公钥，
/// 采用 lite 平台参数；标准版参数已被官方风控）。
///
/// [mid]/[guid] 必须来自持久化的 [KugouDevice]（同一安装长期复用），
/// 否则每次注册都是「新设备」，是账号风控的高危信号。缺省仅用于测试兜底。
Future<String> kgRegisterDevice({
  String? mid,
  String? guid,
  String dfid = '-',
}) async {
  mid ??= kgCalcMid(kgRandomString(16));
  guid ??= kgMd5(kgRandomString(24));
  // 首次注册时调用方可能传空串（设备还没有 dfid）；服务端按 '-' 识别。
  final effectiveDfid = dfid.isEmpty ? '-' : dfid;
  final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // imei/uuid 用同一设备 GUID（对齐 KUGOU_API_GUID = UUID v4）
  final device = <String, dynamic>{..._kgDevice, 'imei': guid, 'uuid': guid};

  // AES 加密设备信息（密钥随请求回传，用于解密响应）
  final secretKey = kgRandomString(6).toLowerCase();
  final cipher = kgAesEncryptBase64(jsonEncode(device), secretKey);

  // RSA 加密 {aes, uid, token}（概念版 lite 公钥）
  final p = kgRsaPkcs1EncryptHex(
    jsonEncode({'aes': secretKey, 'uid': 0, 'token': ''}),
    pem: kgLitePublicKeyPem,
  );

  final params = <String, dynamic>{
    'part': 1,
    'platid': 1,
    'p': p,
    'dfid': effectiveDfid,
    'mid': mid,
    'uuid': '-',
    'appid': kgLiteAppid,
    'clientver': kgLiteClientver,
    'clienttime': ts,
  };
  params['signature'] = kgSignature(params, data: cipher, salt: kgLiteSignSalt);

  final uri = Uri.parse('$kgRegisterUrl?${kgQueryString(params)}');
  final bytes = await kgPost(
    uri,
    body: cipher,
    headers: {
      'User-Agent': kgAndroidUa,
      'dfid': effectiveDfid,
      'clienttime': '$ts',
      'mid': mid,
      'kg-rc': '1',
      'kg-thash': '5d816a0',
      'kg-rec': '1',
      'kg-rf': 'B9EDA08A64250DEFFBCADDEE00F8F25F',
      'Content-Type': 'text/plain;charset=utf-8',
    },
  );

  final text = kgAesDecryptString(base64.encode(bytes), secretKey);
  final body = jsonDecode(text);
  if (body is! Map<String, dynamic>) throw KgApiException('register_dev 响应异常');
  final registered = body['data'] is Map
      ? body['data']['dfid']?.toString()
      : null;
  if (registered == null || registered.isEmpty) {
    throw KgApiException('register_dev 未返回 dfid: $text');
  }
  return registered;
}
