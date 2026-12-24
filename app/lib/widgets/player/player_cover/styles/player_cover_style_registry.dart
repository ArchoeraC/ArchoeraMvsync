// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 播放页封面样式注册表。
///
/// 新增样式：在 `styles/` 新建模块实现 [PlayerCoverStyle]，加进
/// [playerCoverStyles] 并在偏好白名单 `playerCoverStyles` 与设置页登记同一 id。
library;

import 'cassette_cover_style.dart';
import 'player_cover_style.dart';
import 'vinyl_cover_style.dart';

const List<PlayerCoverStyle> playerCoverStyleList = <PlayerCoverStyle>[
  NormalPlayerCoverStyle(),
  VinylPlayerCoverStyle(),
  CassettePlayerCoverStyle(),
];

final Map<String, PlayerCoverStyle> _stylesById = <String, PlayerCoverStyle>{
  for (final style in playerCoverStyleList) style.id: style,
};

PlayerCoverStyle playerCoverStyleFor(String id) =>
    _stylesById[id] ?? _stylesById['normal']!;
