// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// GBK / GB18030 双字节解码（KW 歌词正文不是 UTF-8）。
///
/// Dart 标准库只有 UTF-8 / Latin-1，没有中文双字节编码。这里带一张
/// **GBK 码位表**（生成物 [kGbkTable]，由 `app/tool/gen_gbk_table.dart`
/// 借助系统 iconv 导出），覆盖简体常用区与扩展区的绝大多数字符；表外字符回退
/// 为 `□`，ASCII 原样保留。服务端若返回 UTF-8（部分接口已统一），UTF-8 分支
/// 会先命中，不走本表。
library;

import 'dart:convert';

import 'gbk_table.dart';

/// 解码 GBK / GB18030 字节流（先试严格 UTF-8，失败回退 GBK 表）。
///
/// GB18030 四字节序列（0x81–0xFE 0x30–0x39 …）出现时按表外处理——歌词正文
/// 不会用到这些码位。
String decodeGb18030(List<int> bytes) {
  if (bytes.isEmpty) return '';
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return _decodeGbk(bytes);
  }
}

String _decodeGbk(List<int> bytes) {
  final sb = StringBuffer();
  var i = 0;
  while (i < bytes.length) {
    final b = bytes[i];
    if (b < 0x80) {
      sb.writeCharCode(b);
      i++;
      continue;
    }
    if (b == 0x80) {
      sb.write('€');
      i++;
      continue;
    }
    if (i + 1 >= bytes.length) {
      sb.write('□');
      break;
    }
    final trail = bytes[i + 1];
    final row = b - kGbkLeadMin;
    final col = trail - kGbkTrailMin;
    if (row >= 0 &&
        row * kGbkTrailCount < kGbkTable.length &&
        col >= 0 &&
        col < kGbkTrailCount) {
      final code = kGbkTable[row * kGbkTrailCount + col];
      if (code != 0) {
        sb.writeCharCode(code);
        i += 2;
        continue;
      }
    }
    sb.write('□');
    i += 2;
  }
  return sb.toString();
}
