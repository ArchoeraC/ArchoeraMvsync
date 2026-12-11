// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// RSA 公钥解析与加密原语（网易云 / 酷狗共用）。
///
/// 只服务平台 API 的 `encSecKey` / `p` / `pk` 字段：SPKI PEM → (n, e)，
/// 以及两种加密：
/// - 裸加密（RSA_NO_PADDING，模幂后按模长补零）——网易云 weapi、酷狗
///   `cryptoRSAEncrypt` / `rsaRawEncrypt`；
/// - PKCS#1 v1.5——酷狗 `rsaEncrypt2`。
///
/// DER 游标只认 SEQUENCE / INTEGER / BIT STRING（SPKI 里出现的那几种），
/// 不做通用 ASN.1 解析。加密基础库用 pointycastle（PKCS#1 填充）+ Dart
/// 内置 BigInt（裸加密模幂）。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

/// RSA 公钥的 (模数 n, 公钥指数 e)。
typedef RsaPublicKeyParts = (BigInt, BigInt);

/// 裸加密时明文的补零方向。
///
/// 两种上游写法把明文当成不同的大整数，输出互不相同，不可混用：
/// - [low]：明文靠右（左侧补 0），等价于「明文按大端读成整数」——网易云；
/// - [high]：明文靠左（右侧补 0），等价于「明文左移后取高位」——酷狗。
enum RsaRawAlign { low, high }

/// 简易 DER 游标（SPKI/RSAPublicKey 结构足够用）。
class _DerCursor {
  _DerCursor(this._data);

  final List<int> _data;
  int _pos = 0;

  /// 读一个 TLV，返回 (tag, content)。
  (int, Uint8List) read() {
    final tag = _data[_pos++];
    var len = _data[_pos++];
    if (len & 0x80 != 0) {
      final n = len & 0x7f;
      len = 0;
      for (var i = 0; i < n; i++) {
        len = (len << 8) | _data[_pos++];
      }
    }
    final content = Uint8List.fromList(_data.sublist(_pos, _pos + len));
    _pos += len;
    return (tag, content);
  }
}

/// 大端字节 → BigInt。
BigInt _bytesToBigInt(List<int> bytes) {
  var result = BigInt.zero;
  for (final b in bytes) {
    result = (result << 8) | BigInt.from(b);
  }
  return result;
}

RsaPublicKeyParts? _cachedKey;
String? _cachedPem;

/// 从 SPKI PEM 提取 RSA 模数 n 与公钥指数 e。
///
/// 结果按 PEM 字符串缓存（只缓存最近一次）：各平台公钥都是编译期常量，
/// 反复调用只解析一次。缓存命中与否不影响返回值。
RsaPublicKeyParts rsaPublicKeyFromPem(String pem) {
  final cached = _cachedKey;
  if (cached != null && _cachedPem == pem) return cached;
  final b64 = pem.replaceAll(
    RegExp(r'-----BEGIN PUBLIC KEY-----|-----END PUBLIC KEY-----|\s'),
    '',
  );
  final der = _DerCursor(base64.decode(b64));
  final (_, outer) = der.read(); // SEQUENCE（整包）
  final seq = _DerCursor(outer);
  seq.read(); // SEQUENCE（算法 OID + NULL）
  final (_, bitStr) = seq.read(); // BIT STRING
  final bits = _DerCursor(bitStr.sublist(1)); // 跳过未使用位字节（0x00）
  final (_, inner) = bits.read(); // SEQUENCE（RSAPublicKey）
  final iseq = _DerCursor(inner);
  final (_, nBytes) = iseq.read(); // INTEGER n
  final (_, eBytes) = iseq.read(); // INTEGER e
  final key = (_bytesToBigInt(nBytes), _bytesToBigInt(eBytes));
  _cachedKey = key;
  _cachedPem = pem;
  return key;
}

/// RSA 裸加密（RSA_NO_PADDING）→ hex。
///
/// 明文补 0 到模长（1024bit 公钥即 128 字节）后整体模幂，输出定长
/// `模长*2` 位 hex（高位补 0）。[align] 决定补零方向，见 [RsaRawAlign]；
/// [upper] 控制 hex 大小写。裸加密与 PKCS#1 填充完全不同，不可混用。
String rsaRawEncryptHex(
  String text,
  RsaPublicKeyParts key, {
  required RsaRawAlign align,
  bool upper = false,
}) {
  final (n, e) = key;
  final size = (n.bitLength + 7) >> 3; // 模长字节数（1024bit → 128）
  final data = utf8.encode(text);
  final padded = Uint8List(size);
  if (align == RsaRawAlign.low) {
    padded.setAll(size - data.length, data);
  } else {
    padded.setAll(0, data);
  }
  final hex = _bytesToBigInt(padded)
      .modPow(e, n)
      .toRadixString(16)
      .padLeft(size * 2, '0');
  return upper ? hex.toUpperCase() : hex;
}

/// RSA PKCS#1 v1.5 加密 → hex（[upper] 控制 hex 大小写）。
///
/// 填充含随机字节，同一明文每次输出不同——调用方只应依赖长度与字符集。
String rsaPkcs1EncryptHex(
  String text,
  RsaPublicKeyParts key, {
  bool upper = false,
}) {
  final (n, e) = key;
  final cipher = PKCS1Encoding(RSAEngine());
  cipher.init(true, PublicKeyParameter<RSAPublicKey>(RSAPublicKey(n, e)));
  final hex = cipher
      .process(utf8.encode(text))
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
  return upper ? hex.toUpperCase() : hex;
}
