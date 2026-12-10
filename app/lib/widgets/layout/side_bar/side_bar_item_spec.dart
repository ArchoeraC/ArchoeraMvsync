// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 侧边栏导航项的声明式目录：稳定 key + 分组 + 分支 index + 图标。
///
/// 导航项不再在视图里拼元组 / 手写分支：目录是一份常量列表，分组与过滤
/// （用户自定义顺序、隐藏 key、下载模块开关）由 [buildSideBarGroups] 纯函数
/// 完成，视图只负责渲染。文案不进目录（常量列表不能持有 l10n），改由
/// [SideBarItemSpec.label] 按 key 解析。
library;

import 'package:material_ui/material_ui.dart';

import '../../../l10n/generated/app_localizations.dart';

import 'package:archoera_mvsync/eta/icon/eta_icons.dart';

/// 侧边栏导航分组（`values` 顺序即渲染顺序）。
enum SideBarGroup {
  /// 音乐：首页 / 音乐库 / 流媒体。
  music,

  /// 个人：我喜欢 / 收藏 / 历史 / 下载。
  personal,
}

/// 一个侧边栏导航项的规格。
class SideBarItemSpec {
  const SideBarItemSpec(
    this.key,
    this.group,
    this.branchIndex,
    this.icon,
    this.selectedIcon,
  );

  /// 稳定 key（与 `prefs.sidebarOrder` / `sidebarHiddenKeys` 一致）。
  final String key;

  final SideBarGroup group;

  /// 壳分支 index（`StatefulNavigationShell.goBranch`）。
  final int branchIndex;

  final IconData icon;
  final IconData selectedIcon;

  /// 文案（已本地化）；未知 key 回退为 key 本身。
  String label(AppLocalizations l10n) => switch (key) {
    'home' => l10n.sidebarHome,
    'library' => l10n.sidebarLibrary,
    'streaming' => l10n.sidebarStreaming,
    'liked' => l10n.sidebarLiked,
    'favorites' => l10n.sidebarFavorites,
    'history' => l10n.sidebarHistory,
    'download' => l10n.sidebarDownload,
    _ => key,
  };
}

/// 一组导航项（标题 + 项）。
class SideBarGroupSpec {
  const SideBarGroupSpec({required this.title, required this.items});

  /// 分组标题（已本地化）。
  final String title;

  final List<SideBarItemSpec> items;
}

/// 内建导航项目录（只放内容入口；工具入口走顶栏）。
///
/// 渲染顺序不取本列表顺序，而由用户自定义顺序（`AppPrefs.sidebarOrder`）决定。
const List<SideBarItemSpec> kSideBarCatalog = <SideBarItemSpec>[
  SideBarItemSpec(
    'home',
    SideBarGroup.music,
    0,
    EtaIcons.homeOutline,
    EtaIcons.home,
  ),
  SideBarItemSpec(
    'library',
    SideBarGroup.music,
    1,
    EtaIcons.music2Outline,
    EtaIcons.music2,
  ),
  SideBarItemSpec(
    'streaming',
    SideBarGroup.music,
    7,
    EtaIcons.serverOutline,
    EtaIcons.server,
  ),
  SideBarItemSpec(
    'liked',
    SideBarGroup.personal,
    2,
    EtaIcons.heartOutline,
    EtaIcons.heart,
  ),
  SideBarItemSpec(
    'favorites',
    SideBarGroup.personal,
    3,
    EtaIcons.starOutline,
    EtaIcons.star,
  ),
  SideBarItemSpec(
    'history',
    SideBarGroup.personal,
    4,
    EtaIcons.history,
    EtaIcons.history,
  ),
  SideBarItemSpec(
    'download',
    SideBarGroup.personal,
    5,
    EtaIcons.downloadOutline,
    EtaIcons.download,
  ),
];

/// 按偏好过滤并分组导航项。
///
/// [order] 为用户自定义顺序（`AppPrefs.sidebarOrder`，已归一化补齐）；
/// [hidden] 为隐藏 key；[downloadModuleEnabled] 决定「下载」入口是否出现。
/// 组内项全部被过滤掉时不返回该组（不渲染空标题）。
List<SideBarGroupSpec> buildSideBarGroups({
  required AppLocalizations l10n,
  required List<String> order,
  required Set<String> hidden,
  required bool downloadModuleEnabled,
}) {
  final byKey = <String, SideBarItemSpec>{
    for (final item in kSideBarCatalog) item.key: item,
  };

  List<SideBarItemSpec> itemsOf(SideBarGroup group) {
    final out = <SideBarItemSpec>[];
    // 按用户自定义顺序遍历
    for (final key in order) {
      final item = byKey[key];
      if (item == null || item.group != group) continue;
      if (hidden.contains(key)) continue;
      if (key == 'download' && !downloadModuleEnabled) continue;
      out.add(item);
    }
    return out;
  }

  final groups = <SideBarGroupSpec>[];
  for (final group in SideBarGroup.values) {
    final items = itemsOf(group);
    if (items.isEmpty) continue;
    groups.add(SideBarGroupSpec(title: _titleOf(l10n, group), items: items));
  }
  return groups;
}

String _titleOf(AppLocalizations l10n, SideBarGroup group) => switch (group) {
  SideBarGroup.music => l10n.sidebarGroupMusic,
  SideBarGroup.personal => l10n.sidebarGroupPersonal,
};
