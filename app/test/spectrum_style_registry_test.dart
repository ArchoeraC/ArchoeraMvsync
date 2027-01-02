// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 频谱样式注册表守卫：
/// - `spectrumStyles`（偏好白名单）与注册表 id 集合必须一致，避免设置里能
///   选到未注册样式、或注册了却无法持久化；
/// - 未知 id 一律回退 `bars`（旧数据/降级安全）。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/stores/prefs_player.dart';
import 'package:archoera_mvsync/widgets/player/spectrum_view/styles/spectrum_style_registry.dart';

void main() {
  test('registry ids match the prefs whitelist', () {
    final ids = spectrumStyleRenderers.map((style) => style.id).toSet();
    expect(ids, equals(spectrumStyles));
  });

  test('an unknown style falls back to bars', () {
    expect(spectrumStyleRendererFor('bars').id, 'bars');
    expect(spectrumStyleRendererFor('legacy').id, 'legacy');
    expect(spectrumStyleRendererFor('wave').id, 'wave');
    expect(spectrumStyleRendererFor('waveUp').id, 'waveUp');
    expect(spectrumStyleRendererFor('not-a-spectrum').id, 'bars');
    expect(spectrumStyleRendererFor('').id, 'bars');
  });

  test('every spectrum style id is unique', () {
    final ids = spectrumStyleRenderers.map((style) => style.id).toList();
    expect(ids.toSet().length, ids.length);
  });
}
