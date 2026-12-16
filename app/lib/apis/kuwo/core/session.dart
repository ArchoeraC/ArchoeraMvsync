// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// KW 登录会话 / 安装级设备身份（宿主 [SessionStore] 注入）。
///
/// 两层分开存储，与 KG / QM 同款约定：
/// - `kuwo`：登录会话（`uid` / `sid` / 昵称 / 头像 / 虚拟用户 id）；
/// - `kuwo_device`：设备身份（`devid` 注册号 / `sx` 随机串 / `mac` 兜底）。
///
/// 退出登录只清登录会话，**保留设备号**——同一安装换账号重登若变成新设备，
/// 会被服务端当作设备农场（KG / QM 同款风控经验）。
library;

import 'dart:math';

import '../../runtime.dart';

/// 登录会话在宿主会话存储中的平台键。
const kwSessionPlatform = 'kuwo';

/// 设备身份在宿主会话存储中的平台键。
const kwDevicePlatformKey = 'kuwo_device';

/// 当前登录会话（未登录返回空 Map）。
Map<String, String> kwSession() =>
    getRuntime().sessionStore.get(kwSessionPlatform);

/// 当前设备身份（首次运行可能为空）。
Map<String, String> kwDeviceInfo() =>
    getRuntime().sessionStore.get(kwDevicePlatformKey);

/// 登录 uid（未登录返回空串）。
String kwUid() => (kwSession()['uid'] ?? '').trim();

/// 登录 sid（未登录返回空串）。
String kwSid() => (kwSession()['sid'] ?? '').trim();

/// 是否已登录（uid + sid 均非空）。
bool get kwLoggedIn => kwUid().isNotEmpty && kwSid().isNotEmpty;

/// 设备号：注册值优先，缺失时返回空串（调用方按 0 / 空兜底）。
String kwDevId() => (kwDeviceInfo()['devid'] ?? '').trim();

/// 设备随机串 `sx`（登录参数 tag；缺失时生成并持久化）。
String kwDeviceSx() {
  final saved = (kwDeviceInfo()['sx'] ?? '').trim();
  if (saved.isNotEmpty) return saved;
  final sx = kwMakeSx();
  kwSaveDevice({'sx': sx});
  return sx;
}

/// 合并写入登录会话。
void kwSaveSession(Map<String, String> values) {
  final store = getRuntime().sessionStore;
  store.save(kwSessionPlatform, {...store.get(kwSessionPlatform), ...values});
}

/// 合并写入设备身份。
void kwSaveDevice(Map<String, String> values) {
  final store = getRuntime().sessionStore;
  store.save(kwDevicePlatformKey, {
    ...store.get(kwDevicePlatformKey),
    ...values,
  });
}

/// 退出登录：保留设备身份，清空会话。
void kwClearSession() {
  final store = getRuntime().sessionStore;
  final device = store.get(kwDevicePlatformKey);
  store.clear(kwSessionPlatform);
  if (device.isNotEmpty) store.save(kwDevicePlatformKey, device);
}

/// 生成设备随机串 `sx`：2 大写 + 2 小写 + 4 数字，洗牌后拼接。
///
/// 对齐客户端 `0x101c1d60`（`sx` 只是客户端自述标识，不参与签名）。
String kwMakeSx([Random? random]) {
  final rng = random ?? Random.secure();
  const upper = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
  const lower = 'abcdefghijklmnopqrstuvwxyz';
  const digits = '0123456789';
  final chars = <String>[
    upper[rng.nextInt(upper.length)],
    upper[rng.nextInt(upper.length)],
    lower[rng.nextInt(lower.length)],
    lower[rng.nextInt(lower.length)],
    for (var i = 0; i < 4; i++) digits[rng.nextInt(digits.length)],
  ];
  for (var i = chars.length - 1; i > 0; i--) {
    final j = rng.nextInt(i + 1);
    final tmp = chars[i];
    chars[i] = chars[j];
    chars[j] = tmp;
  }
  return chars.join();
}
