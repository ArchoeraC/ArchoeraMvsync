// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 播放页布局注册表守卫：
/// - `coverLayouts`（偏好白名单）与注册表 id 集合必须一致，避免设置里能选到
///   未注册布局、或注册了却无法持久化；
/// - 未知 id 一律回退 `default`（旧数据/降级安全）。
library;

import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/l10n/generated/app_localizations.dart';
import 'package:archoera_mvsync/pages/player/layouts/player_layout.dart';
import 'package:archoera_mvsync/stores/prefs_player.dart';

void main() {
  test('registry ids match the preference whitelist', () {
    final ids = playerLayouts.map((layout) => layout.id).toSet();
    expect(ids, equals(coverLayouts));
  });

  test('an unknown layout falls back to default', () {
    expect(playerLayoutFor('default').id, 'default');
    expect(playerLayoutFor('fullscreen').id, 'fullscreen');
    expect(playerLayoutFor('vutron').id, 'vutron');
    expect(playerLayoutFor('not-a-layout').id, 'default');
    expect(playerLayoutFor('').id, 'default');
  });

  test('every layout id is unique', () {
    final ids = playerLayouts.map((layout) => layout.id).toList();
    expect(ids.toSet().length, ids.length);
  });

  test('every layout has a non-empty and distinct localized name', () {
    final l10n = lookupAppLocalizations(const Locale('zh'));
    final labels = {
      for (final layout in playerLayouts) playerLayoutLabel(l10n, layout.id),
    };
    expect(labels, hasLength(playerLayouts.length));
    expect(labels.any((label) => label.trim().isEmpty), isFalse);
  });
}
