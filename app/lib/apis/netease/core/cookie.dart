// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Cookie 解析与拼装——对齐 apis/netease/core/cookie.ts。
library;

/// 将 cookie 字符串转换为对象
Map<String, String> nmCookieToJson(String? cookie) {
  if (cookie == null || cookie.isEmpty) return {};
  final obj = <String, String>{};
  for (final item in cookie.split(';')) {
    final eq = item.indexOf('=');
    if (eq <= 0) continue;
    obj[item.substring(0, eq).trim()] = item.substring(eq + 1).trim();
  }
  return obj;
}

/// 将对象转换为 cookie 字符串（键值做 URI 编码，对齐 encodeURIComponent）
String nmCookieObjToString(Map<String, dynamic> cookie) => cookie.entries
    .map(
      (e) =>
          '${Uri.encodeComponent(e.key)}=${Uri.encodeComponent('${e.value}')}',
    )
    .join('; ');

/// 将有序键值对拼成 cookie 字符串：`k=v; k=v`，**不做 URI 编码**。
///
/// 与 [nmCookieObjToString] 的区别只在编码：客户端日志接口（NCBL）按原始
/// 字符校验 cookie，`appver=3.1.35.205293`、`_ntes_nnid=<hex>,<ts>` 这类值
/// 编码成 `%2E` / `%2C` 后会被判为无效。值按 Dart 插值写出（null → `null`），
/// 与历史拼接实现逐字节一致。
String nmCookiePairsToString(Iterable<(String, Object?)> pairs) =>
    pairs.map((p) => '${p.$1}=${p.$2}').join('; ');
