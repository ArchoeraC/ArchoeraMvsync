// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Bilibili 响应字段归一与分页解析（纯函数，便于本地夹具测试）。
///
/// 各模块只声明自己的端点参数与字段映射；凡是「B 站返回形状 → Dart 值」的
/// 通用步骤（宽松整数、实体解码、数组行归一、页游标、总数兜底）都放这里。
///
/// 文本清洗有三档**语义不同**的用途，刻意分开而不是硬合并：
/// - [bilibiliHtmlText]：标题 / 分P名，剥全部 HTML 标签后解码实体；
/// - [bilibiliHighlightText]：搜索结果，只剥 `<em>` 高亮并折叠空白；
/// - [bilibiliPlainText]：评论正文，纯文本，**不剥标签**（正文里合法 `<3` 等保留）。
library;

/// 宽松整数解析：`num` 取整，字符串走 `int.tryParse`，其余返回 null。
///
/// B 站同一字段在不同端点会混用数字 / 字符串（如 `media_count: '3'`），
/// 统一走这里，避免各模块各写一份。
int? bilibiliInt(Object? value) {
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value);
  return null;
}

/// id 字段（`cid` / `mid` / `root` / `rpid`）→ 十进制字符串。
///
/// B 站用 `0`（或缺失）表示「无」，统一归一为 null。
String? bilibiliIdText(Object? raw) {
  final value = bilibiliInt(raw);
  return value == null || value <= 0 ? null : '$value';
}

/// 数组字段 → 对象行迭代器，跳过非对象条目（混排结果 / 占位 null）。
///
/// 绑定 `data.list`、`data.medias`、`data.result`、`pages` 等所有列表字段：
/// 只做「数组里挑出对象」的形状归一，字段语义留给调用方。
Iterable<Map<String, dynamic>> bilibiliRows(Object? raw) sync* {
  if (raw is! List) return;
  for (final entry in raw) {
    if (entry is Map) yield Map<String, dynamic>.from(entry);
  }
}

/// 标题 / 分P名等 HTML 文本：剥全部标签，再解码实体，去首尾空白。
///
/// 顺序不可颠倒：先剥标签再解码，正文里编码成 `&lt;` 的字符才不会被误剥。
String bilibiliHtmlText(Object? raw) =>
    _bilibiliText(raw, strip: _kBilibiliTagPattern);

/// 搜索结果文本：只剥 `<em>` 高亮标签（大小写不敏感、允许属性），
/// 再解码实体并折叠空白（换行 / 连续空格 / `&nbsp;` → 单空格）。
///
/// 不能剥全部标签：搜索结果标题里可能带合法的 `<3` 之类文本。
String bilibiliHighlightText(Object? raw) =>
    _bilibiliText(raw, strip: _kBilibiliEmPattern, collapseWhitespace: true);

/// 评论正文：只解码实体 + 去首尾空白，**不剥任何标签**。
///
/// 评论是纯文本（表情靠 `content.emote` 占位符）；以前用 `<[^>]*>` 全剥会把
/// 正文里合法的 `<3`、`<>` 之类文本吃掉。
String bilibiliPlainText(Object? raw) => _bilibiliText(raw);

/// 页游标分页（`pn` / `ps` 接口）：`has_more` 优先，缺失时按「本页是否满页」
/// 推断；返回下一页页码（与调用方 `page` 同单位），null = 没有更多。
String? bilibiliNextPageCursor(
  Map<String, dynamic> data, {
  required int page,
  required int pageSize,
  required int count,
}) {
  final hasMore = data['has_more'];
  final more = hasMore is bool ? hasMore : count >= pageSize;
  return more ? '${page + 1}' : null;
}

/// 总数兜底：服务端 `all_count` / `count` 偶尔小于本页实际条目数。
int bilibiliTotalAtLeast(int total, int itemCount) =>
    total < itemCount ? itemCount : total;

final RegExp _kBilibiliTagPattern = RegExp(r'<[^>]*>');

/// 只命中 `<em ...>` / `</em>`（B 站搜索高亮），带属性与时空白都允许。
final RegExp _kBilibiliEmPattern = RegExp(
  r'<\s*em(?:\s[^>]*)?>|<\s*/\s*em\s*>',
  caseSensitive: false,
);

String _bilibiliText(
  Object? raw, {
  RegExp? strip,
  bool collapseWhitespace = false,
}) {
  var text = raw?.toString() ?? '';
  if (strip != null) text = text.replaceAll(strip, '');
  text = text
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&');
  if (collapseWhitespace) {
    text = text.replaceAll(RegExp(r'[ \t\r\n\u00a0]+'), ' ');
  }
  return text.trim();
}
