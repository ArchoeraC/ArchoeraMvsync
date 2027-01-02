// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 防伪签名回归：官方负载验签通过；篡改负载/换公钥一律失败；缺失不抛异常。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/app/watermark.dart';

void main() {
  test('the official payload verifies', () {
    expect(archoeraWatermark, 'ARCHOERA DESIGNED');
    expect(archoeraWatermarkPayload, contains('ARCHOERA DESIGNED'));
    expect(verifyArchoeraWatermark(), isTrue);
  });

  test('verification fails on a tampered payload (it cannot be forged without the private key)', () {
    expect(
      verifyWatermarkData(
        payload: 'ARCHOERA DESIGNED|ArchoeraMvsync|EvilFork|MIT',
        pubKeyHex: archoeraWatermarkPubKeyHex,
        sigDerHex: archoeraWatermarkSigDerHex,
      ),
      isFalse,
    );
  });

  test('verification fails for illegal / foreign public keys (no throw)', () {
    expect(
      verifyWatermarkData(
        payload: archoeraWatermarkPayload,
        pubKeyHex: '04${'00' * 64}',
        sigDerHex: archoeraWatermarkSigDerHex,
      ),
      isFalse,
    );
    expect(
      verifyWatermarkData(
        payload: archoeraWatermarkPayload,
        pubKeyHex: archoeraWatermarkPubKeyHex,
        sigDerHex: 'not-hex',
      ),
      isFalse,
    );
  });
}
