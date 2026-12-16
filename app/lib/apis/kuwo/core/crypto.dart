// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// KW 参数加密。
///
/// 酷我客户端所有带账号态的请求参数都走同一套组合：
///
/// ```
/// q = Base64( DES_ECB( pubkey(明文), key[:8] ) )
/// ```
///
/// - 密钥装载只取 key 字符串**前 8 字节**，不做哈希（客户端 `0x10119eb0`）；
/// - DES 为标准实现（ECB、无 IV），尾部不足 8 字节补 `0x00` 再加密一块；
/// - Base64 为标准字母表 `A–Za–z0–9+/`，未做 URL-safe 替换。
///
/// 三把密钥（前 8 字节）：
///
/// | 用途 | 原串 | 有效密钥 |
/// |---|---|---|
/// | 登录参数 | `kw@#d09b` | `kw@#d09b` |
/// | 取流参数 | `MUSIC.*#$2016` | `MUSIC.*#` |
/// | 虚拟用户关联 | `imbadboy@!153` | `imbadboy` |
library;

import 'dart:convert';
import 'dart:typed_data';

/// 登录参数密钥（`login_kw` / `login_sms` / `auto_login` 的 `q=`）。
const kwLoginKey = 'kw@#d09b';

/// 取流参数密钥（`mobi.s` 的 `q=`；客户端只取前 8 字节 `MUSIC.*#`）。
const kwFetchKey = 'MUSIC.*#\$2016';

// ── DES 常量表（标准 DES，FIPS 46-3）───────────────────────────────

const List<int> _ip = [
  58, 50, 42, 34, 26, 18, 10, 2, 60, 52, 44, 36, 28, 20, 12, 4, //
  62, 54, 46, 38, 30, 22, 14, 6, 64, 56, 48, 40, 32, 24, 16, 8,
  57, 49, 41, 33, 25, 17, 9, 1, 59, 51, 43, 35, 27, 19, 11, 3,
  61, 53, 45, 37, 29, 21, 13, 5, 63, 55, 47, 39, 31, 23, 15, 7,
];

const List<int> _fp = [
  40, 8, 48, 16, 56, 24, 64, 32, 39, 7, 47, 15, 55, 23, 63, 31, //
  38, 6, 46, 14, 54, 22, 62, 30, 37, 5, 45, 13, 53, 21, 61, 29,
  36, 4, 44, 12, 52, 20, 60, 28, 35, 3, 43, 11, 51, 19, 59, 27,
  34, 2, 42, 10, 50, 18, 58, 26, 33, 1, 41, 9, 49, 17, 57, 25,
];

const List<int> _e = [
  32, 1, 2, 3, 4, 5, 4, 5, 6, 7, 8, 9, //
  8, 9, 10, 11, 12, 13, 12, 13, 14, 15, 16, 17,
  16, 17, 18, 19, 20, 21, 20, 21, 22, 23, 24, 25,
  24, 25, 26, 27, 28, 29, 28, 29, 30, 31, 32, 1,
];

const List<int> _p = [
  16, 7, 20, 21, 29, 12, 28, 17, 1, 15, 23, 26, 5, 18, 31, 10, //
  2, 8, 24, 14, 32, 27, 3, 9, 19, 13, 30, 6, 22, 11, 4, 25,
];

const List<int> _pc1 = [
  57, 49, 41, 33, 25, 17, 9, 1, 58, 50, 42, 34, 26, 18, //
  10, 2, 59, 51, 43, 35, 27, 19, 11, 3, 60, 52, 44, 36,
  63, 55, 47, 39, 31, 23, 15, 7, 62, 54, 46, 38, 30, 22,
  14, 6, 61, 53, 45, 37, 29, 21, 13, 5, 28, 20, 12, 4,
];

const List<int> _pc2 = [
  14, 17, 11, 24, 1, 5, 3, 28, 15, 6, 21, 10, //
  23, 19, 12, 4, 26, 8, 16, 7, 27, 20, 13, 2,
  41, 52, 31, 37, 47, 55, 30, 40, 51, 45, 33, 48,
  44, 49, 39, 56, 34, 53, 46, 42, 50, 36, 29, 32,
];

const List<int> _shifts = [
  1, 1, 2, 2, 2, 2, 2, 2, 1, 2, 2, 2, 2, 2, 2, 1,
];

const List<List<int>> _sBoxes = [
  [
    14, 4, 13, 1, 2, 15, 11, 8, 3, 10, 6, 12, 5, 9, 0, 7, //
    0, 15, 7, 4, 14, 2, 13, 1, 10, 6, 12, 11, 9, 5, 3, 8,
    4, 1, 14, 8, 13, 6, 2, 11, 15, 12, 9, 7, 3, 10, 5, 0,
    15, 12, 8, 2, 4, 9, 1, 7, 5, 11, 3, 14, 10, 0, 6, 13,
  ],
  [
    15, 1, 8, 14, 6, 11, 3, 4, 9, 7, 2, 13, 12, 0, 5, 10, //
    3, 13, 4, 7, 15, 2, 8, 14, 12, 0, 1, 10, 6, 9, 11, 5,
    0, 14, 7, 11, 10, 4, 13, 1, 5, 8, 12, 6, 9, 3, 2, 15,
    13, 8, 10, 1, 3, 15, 4, 2, 11, 6, 7, 12, 0, 5, 14, 9,
  ],
  [
    10, 0, 9, 14, 6, 3, 15, 5, 1, 13, 12, 7, 11, 4, 2, 8, //
    13, 7, 0, 9, 3, 4, 6, 10, 2, 8, 5, 14, 12, 11, 15, 1,
    13, 6, 4, 9, 8, 15, 3, 0, 11, 1, 2, 12, 5, 10, 14, 7,
    1, 10, 13, 0, 6, 9, 8, 7, 4, 15, 14, 3, 11, 5, 2, 12,
  ],
  [
    7, 13, 14, 3, 0, 6, 9, 10, 1, 2, 8, 5, 11, 12, 4, 15, //
    13, 8, 11, 5, 6, 15, 0, 3, 4, 7, 2, 12, 1, 10, 14, 9,
    10, 6, 9, 0, 12, 11, 7, 13, 15, 1, 3, 14, 5, 2, 8, 4,
    3, 15, 0, 6, 10, 1, 13, 8, 9, 4, 5, 11, 12, 7, 2, 14,
  ],
  [
    2, 12, 4, 1, 7, 10, 11, 6, 8, 5, 3, 15, 13, 0, 14, 9, //
    14, 11, 2, 12, 4, 7, 13, 1, 5, 0, 15, 10, 3, 9, 8, 6,
    4, 2, 1, 11, 10, 13, 7, 8, 15, 9, 12, 5, 6, 3, 0, 14,
    11, 8, 12, 7, 1, 14, 2, 13, 6, 15, 0, 9, 10, 4, 5, 3,
  ],
  [
    12, 1, 10, 15, 9, 2, 6, 8, 0, 13, 3, 4, 14, 7, 5, 11, //
    10, 15, 4, 2, 7, 12, 9, 5, 6, 1, 13, 14, 0, 11, 3, 8,
    9, 14, 15, 5, 2, 8, 12, 3, 7, 0, 4, 10, 1, 13, 11, 6,
    4, 3, 2, 12, 9, 5, 15, 10, 11, 14, 1, 7, 6, 0, 8, 13,
  ],
  [
    4, 11, 2, 14, 15, 0, 8, 13, 3, 12, 9, 7, 5, 10, 6, 1, //
    13, 0, 11, 7, 4, 9, 1, 10, 14, 3, 5, 12, 2, 15, 8, 6,
    1, 4, 11, 13, 12, 3, 7, 14, 10, 15, 6, 8, 0, 5, 9, 2,
    6, 11, 13, 8, 1, 4, 10, 7, 9, 5, 0, 15, 14, 2, 3, 12,
  ],
  [
    13, 2, 8, 4, 6, 15, 11, 1, 10, 9, 3, 14, 5, 0, 12, 7, //
    1, 15, 13, 8, 10, 3, 7, 4, 12, 5, 6, 11, 0, 14, 9, 2,
    7, 11, 4, 1, 9, 12, 14, 2, 0, 6, 10, 13, 15, 3, 5, 8,
    2, 1, 14, 7, 4, 10, 8, 13, 15, 12, 9, 0, 3, 5, 6, 11,
  ],
];

/// 取密钥前 8 字节（不足补 0），对齐客户端 `key[0..7]` 装载。
Uint8List kwDesKey(String key) {
  final out = Uint8List(8);
  final bytes = utf8.encode(key);
  for (var i = 0; i < 8 && i < bytes.length; i++) {
    out[i] = bytes[i];
  }
  return out;
}

/// 16 轮子密钥（每轮 48 bit，按位存放）。
List<Uint8List> _subKeys(Uint8List key) {
  // PC-1 是「64 bit 密钥 → 56 bit」，输出位序就是 C/D 的初始排列：
  // 必须只写前 56 位，写成 64 位会越界读 `key[bit >> 3]` 并把后半段错位，
  // 结果是与标准 DES 完全不同的置换（16 轮全错，但自洽——所以只看
  // 「自己 vs 自己」的向量发现不了，必须对 Go / OpenSSL 的已知答案）。
  final k = Uint8List(56);
  for (var i = 0; i < 56; i++) {
    final bit = _pc1[i] - 1;
    k[i] = (key[bit >> 3] >> (7 - (bit & 7))) & 1;
  }
  final c = Uint8List.fromList(k.sublist(0, 28));
  final d = Uint8List.fromList(k.sublist(28));
  final keys = <Uint8List>[];
  for (var round = 0; round < 16; round++) {
    for (var s = 0; s < _shifts[round]; s++) {
      final c0 = c[0];
      final d0 = d[0];
      for (var i = 0; i < 27; i++) {
        c[i] = c[i + 1];
        d[i] = d[i + 1];
      }
      c[27] = c0;
      d[27] = d0;
    }
    final cd = Uint8List.fromList([...c, ...d]);
    final sub = Uint8List(48);
    for (var i = 0; i < 48; i++) {
      sub[i] = cd[_pc2[i] - 1];
    }
    keys.add(sub);
  }
  return keys;
}

/// 加密单个 8 字节分组（原地写入 [out]）。
void _encryptBlock(Uint8List block, List<Uint8List> keys, Uint8List out) {
  final bits = Uint8List(64);
  for (var i = 0; i < 64; i++) {
    bits[i] = (block[(_ip[i] - 1) >> 3] >> (7 - ((_ip[i] - 1) & 7))) & 1;
  }
  var l = Uint8List.fromList(bits.sublist(0, 32));
  var r = Uint8List.fromList(bits.sublist(32));
  for (var round = 0; round < 16; round++) {
    final er = Uint8List(48);
    for (var i = 0; i < 48; i++) {
      er[i] = r[_e[i] - 1] ^ keys[round][i];
    }
    final sOut = Uint8List(32);
    for (var box = 0; box < 8; box++) {
      final b = box * 6;
      final row = (er[b] << 1) | er[b + 5];
      final col = (er[b + 1] << 3) | (er[b + 2] << 2) | (er[b + 3] << 1) | er[b + 4];
      final v = _sBoxes[box][row * 16 + col];
      sOut[box * 4] = (v >> 3) & 1;
      sOut[box * 4 + 1] = (v >> 2) & 1;
      sOut[box * 4 + 2] = (v >> 1) & 1;
      sOut[box * 4 + 3] = v & 1;
    }
    final f = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      f[i] = sOut[_p[i] - 1];
    }
    final next = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      next[i] = l[i] ^ f[i];
    }
    l = r;
    r = next;
  }
  final merged = Uint8List(64);
  merged.setRange(0, 32, r);
  merged.setRange(32, 64, l);
  out.fillRange(0, 8, 0);
  for (var i = 0; i < 64; i++) {
    if (merged[_fp[i] - 1] == 0) continue;
    out[i >> 3] |= 1 << (7 - (i & 7));
  }
}

/// DES-ECB 加密（补零到 8 字节块，无 PKCS 填充）。
Uint8List kwDesEncrypt(Uint8List plain, String key) {
  final keys = _subKeys(kwDesKey(key));
  final padded = ((plain.length + 7) ~/ 8) * 8;
  final input = Uint8List(padded == 0 ? 8 : padded)..setRange(0, plain.length, plain);
  final out = Uint8List(input.length);
  final block = Uint8List(8);
  final enc = Uint8List(8);
  for (var off = 0; off < input.length; off += 8) {
    block.setRange(0, 8, input, off);
    _encryptBlock(block, keys, enc);
    out.setRange(off, off + 8, enc);
  }
  return out;
}

/// `q=` 参数值：`Base64(DES_ECB_ZeroPad(明文, key))`。
///
/// [plain] 为待加密明文（通常已做过一次 `pubkey` 混淆），[key] 为完整密钥串
/// （内部只取前 8 字节）。
String kwEncodeParam(String plain, String key) => base64Encode(
  kwDesEncrypt(Uint8List.fromList(utf8.encode(plain)), key),
);
