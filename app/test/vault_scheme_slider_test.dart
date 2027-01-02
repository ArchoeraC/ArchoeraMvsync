// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/settings/security/vault_scheme_slider.dart';

/// Vault（M 系）合并卡 + 变体滑条的映射纯单测。
///
/// 顺序约定：**按本机威胁模型强度从左到右**（M2B 仅设备 → M1 口令 → M2A 口令+设备），
/// 滑动条语义 = 越往右越强；不按代号字典序（m1/m2a/m2b）。
void main() {
  test('slider order by strength: device only -> passphrase -> passphrase+device', () {
    expect(kVaultSchemeSliderOrder, const ['m2b', 'm1', 'm2a']);
  });

  test('isVaultScheme only accepts the three M tiers (LEGACY/FILK excluded)', () {
    expect(isVaultScheme('m1'), isTrue);
    expect(isVaultScheme('m2a'), isTrue);
    expect(isVaultScheme('m2b'), isTrue);
    expect(isVaultScheme('crypto'), isFalse);
    expect(isVaultScheme('file'), isFalse);
    expect(isVaultScheme(''), isFalse);
  });

  test('scheme <-> slider position are inverse', () {
    for (final s in kVaultSchemeSliderOrder) {
      expect(vaultSchemeAtSliderIndex(vaultSchemeSliderIndex(s)), s);
    }
    expect(vaultSchemeSliderIndex('m2b'), 0);
    expect(vaultSchemeSliderIndex('m1'), 1);
    expect(vaultSchemeSliderIndex('m2a'), 2);
  });

  test('non-M schemes fall back to the strongest tier (the default entry point into Vault)', () {
    expect(vaultSchemeAtSliderIndex(vaultSchemeSliderIndex('crypto')), 'm2a');
    expect(vaultSchemeAtSliderIndex(vaultSchemeSliderIndex('file')), 'm2a');
  });

  test('out-of-range clamping (defensive convergence for Slider float rounding)', () {
    expect(vaultSchemeAtSliderIndex(-1), 'm2b');
    expect(vaultSchemeAtSliderIndex(99), 'm2a');
  });
}
