// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// `register_dev` 设备信封的共享纯数据 / 纯函数。
///
/// `apis/kugou`（概念版 lite 协议层）与 `services/kugou`（风控链路）必须
/// 发出同一形态的设备报文，否则同一安装会呈现两套设备指纹。这里只收敛
/// 两层**逐字节等价**的部分：设备信息模板、注册请求头、GUID 生成。
///
/// 刻意留在各层、不放进本文件的差异：
/// - dfid 取值（协议层固定 `-`，风控链路用已持久化/待注册的 dfid）；
/// - 签名盐与 RSA 公钥来源、请求参数集合与顺序、`User-Agent`；
/// - MID 推导与随机串生成仍走各层的 crypto 模块。
library;

import 'dart:math';

/// `register_dev` 设备信息模板（对齐 `module/register_dev.js` 默认值）。
///
/// `imei` / `uuid` 在模板中的位置固定：Dart 展开后覆写同名键只改值、保留
/// 首次插入位置；删掉或移动这两项会改变 `jsonEncode` 的字节顺序，从而改变
/// AES 信封（服务端仍能解，但与既有报文不再一致）。
const Map<String, Object> kgRegisterDeviceInfoTemplate = <String, Object>{
  'availableRamSize': 4983533568,
  'availableRomSize': 48114719,
  'availableSDSize': 48114717,
  'basebandVer': '',
  'batteryLevel': 100,
  'batteryStatus': 3,
  'brand': 'Redmi',
  'buildSerial': 'unknown',
  'device': 'marble',
  'imei': '',
  'imsi': '',
  'manufacturer': 'Xiaomi',
  'uuid': '',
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

/// 设备信封：模板 + `imei` / `uuid` 复用安装级 GUID（对齐
/// `KUGOU_API_GUID = UUID v4`）。
Map<String, dynamic> kgRegisterDeviceInfo(String guid) => <String, dynamic>{
  ...kgRegisterDeviceInfoTemplate,
  'imei': guid,
  'uuid': guid,
};

/// `register_dev` 风控请求头（注册设备专有，与其它接口的 UA 块无关）。
///
/// [userAgent] 只有风控链路（`services/kugou`）带；概念版协议层不发 UA，
/// 传 `null` 时不写该键。
Map<String, String> kgRegisterDeviceHeaders({
  required String dfid,
  required String mid,
  required int clienttime,
  String? userAgent,
}) => <String, String>{
  'User-Agent': ?userAgent,
  'dfid': dfid,
  'clienttime': '$clienttime',
  'mid': mid,
  'kg-rc': '1',
  'kg-thash': '5d816a0',
  'kg-rec': '1',
  'kg-rf': 'B9EDA08A64250DEFFBCADDEE00F8F25F',
  'Content-Type': 'text/plain;charset=utf-8',
};

/// UUID v4（RFC 4122），用于安装级设备 GUID。
///
/// 默认 `Random.secure()`；测试可注入固定种子的 [Random] 以复现。
String kgUuidV4([Random? random]) {
  final rng = random ?? Random.secure();
  final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40; // version 4
  bytes[8] = (bytes[8] & 0x3f) | 0x80; // variant 10xx
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}
