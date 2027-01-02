// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// KG 安装级设备注册——对齐 apis/kugou/core/device.ts。
///
/// `register_dev` 返回的 dfid 会持久化到 `kugou_device`，与 `services/kugou`
/// 共用同一份设备记录：同一安装跨进程/跨登录复用同一 GUID / MID / dfid，
/// 不随机换设备（风控要点）。
library;

import 'dart:convert';

import 'config.dart';
import 'crypto.dart';
import 'device_profile.dart';
import 'request.dart';
import 'session.dart';
import '../../../l10n/l10n.dart' show currentL10n;

const _kgRegisterUrl = 'https://userservice.kugou.com/risk/v2/r_register_dev';

Future<String>? _registering;

/// 确保有可用的 dfid（首次调用注册设备；并发调用共享同一请求）。
Future<String> kgEnsureDfid() {
  final current = kgDfid();
  if (current.isNotEmpty) return Future.value(current);
  return _registering ??= _registerDevice().whenComplete(() {
    _registering = null;
  });
}

/// 重新注册 dfid（同一 GUID，不换设备）。
///
/// 取流返回 `status=2` 时服务端要求重新验证设备指纹；这里清掉旧 dfid 后
/// 重新走一次 register_dev，与 `services/kugou` 的重试策略一致。
Future<String> kgRefreshDfid() {
  kgSaveDevice({'dfid': ''});
  _registering = null;
  return kgEnsureDfid();
}

Future<String> _registerDevice() async {
  final device = kgDevice();
  final guid = (device['guid'] ?? '').trim().isEmpty
      ? kgUuidV4()
      : device['guid']!.trim();
  final mid = (device['mid'] ?? '').trim().isEmpty
      ? kgCalcMid(guid)
      : device['mid']!.trim();
  final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  final secretKey = kgRandomString(6).toLowerCase();
  final cipher = kgAesEncryptBase64(
    jsonEncode(kgRegisterDeviceInfo(guid)),
    secretKey,
  );
  final p = kgRsaPkcs1EncryptHex(
    jsonEncode({'aes': secretKey, 'uid': kgUserId(), 'token': kgToken()}),
  );

  final params = <String, dynamic>{
    'dfid': '-',
    'mid': mid,
    'uuid': '-',
    'appid': kgLiteAppid,
    'clientver': kgLiteClientver,
    'clienttime': ts,
    'part': 1,
    'platid': 1,
    'p': p,
  };
  params['signature'] = kgSignatureAndroidParams(params, data: cipher);

  final bytes = await kgHttpPostBytes(
    '$_kgRegisterUrl?${kgQueryString(params)}',
    body: cipher,
    headers: kgRegisterDeviceHeaders(dfid: '-', mid: mid, clienttime: ts),
  );

  final Map decoded;
  try {
    final value = jsonDecode(
      kgAesDecryptBase64(base64.encode(bytes), secretKey),
    );
    if (value is! Map) throw const FormatException('not a map');
    decoded = value;
  } catch (_) {
    throw KgApiException(
      currentL10n().kgErrRegisterBadResponse(bytes: bytes.length),
    );
  }
  final data = decoded['data'];
  final dfid = data is Map ? (data['dfid'] ?? '').toString() : '';
  final status = (decoded['status'] as num?)?.toInt();
  if (status != 1 || dfid.isEmpty) {
    throw KgApiException(currentL10n().kgErrRegisterFailed(decoded: '$decoded'));
  }

  kgSaveDevice({'guid': guid, 'mid': mid, 'dfid': dfid});
  return dfid;
}
