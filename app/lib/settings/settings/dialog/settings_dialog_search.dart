// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../settings_dialog.dart';

/// 搜索索引条目：分类 + 标题 + 副标题 + 图标。
class _SearchEntry {
  const _SearchEntry(this.category, this.title, this.subtitle, this.icon);

  final SettingsCategory category;

  /// 设置项标题（同时作为滚动/高亮锚点，与 [SettingsAnchor] 的 label 一致）。
  final String title;
  final String subtitle;
  final IconData icon;
}

/// 搜索框、搜索索引与结果列表。
extension _SettingsDialogSearch on _SettingsDialogState {
  /// 搜索索引 = 源码生成的设置项标题（`settings_search_index.g.dart`）
  /// + 快捷键动作（标题由 [ShortcutAction] 动态生成，无法静态扫描）。
  ///
  /// 索引完全由设置源码派生：新增/改名设置项只要跑一次
  /// `dart run tool/gen_settings_search_index.dart`（各平台构建脚本会自动跑），
  /// 无需手工登记。可见性（开发者模式、下载模块）仍由
  /// [SettingsCategory.visible] 在展示时过滤，不影响关于页长按等彩蛋逻辑。
  List<_SearchEntry> _buildSearchIndex(AppLocalizations l10n) {
    final all = <_SearchEntry>[
      ..._generatedSettingsSearchIndex(l10n),
      for (final a in ShortcutAction.values)
        _SearchEntry(
          SettingsCategory.shortcuts,
          shortcutActionLabel(l10n, a),
          l10n.shortcutHintEdit,
          SettingsCategory.shortcuts.icon,
        ),
    ];
    // 同一分类内按标题去重：小节标题与设置行可能同名（如「界面语言」既是
    // 小节名也是设置项名），重复条目会让结果列表出现两条一模一样的文字。
    // 保留后出现的（设置行在后，副标题更有信息量；锚点也指向它）。
    final byTitle = <String, _SearchEntry>{};
    for (final e in all) {
      byTitle['${e.category.name}\u0000${e.title}'] = e;
    }
    return byTitle.values.toList(growable: false);
  }

  Widget _buildSearchField(ColorScheme scheme, AppLocalizations l10n) {
    return TextField(
      controller: _searchCtrl,
      onChanged: _setQuery,
      style: const TextStyle(fontSize: 13),
      decoration: InputDecoration(
        hintText: l10n.settingsSearchHint,
        prefixIcon: const Icon(EtaIcons.search2, size: 18),
        suffixIcon: _query.isEmpty
            ? null
            : IconButton(
                tooltip: l10n.commonClear,
                iconSize: 16,
                visualDensity: VisualDensity.compact,
                icon: const Icon(EtaIcons.close),
                onPressed: _clearQuery,
              ),
        isDense: true,
      ),
    );
  }

  Widget _buildSearchResults(ColorScheme scheme, AppLocalizations l10n) {
    final q = _query.trim().toLowerCase();
    final devMode = ref.watch(appPrefsProvider).developerMode;
    final downloadModule = ref.watch(appPrefsProvider).downloadModuleEnabled;
    final index = _buildSearchIndex(l10n)
        .where((e) => e.category.visible(devMode, downloadModule))
        .toList();
    final matches = index.where((e) => _searchMatch(e, q, l10n)).toList();
    // 暗号精确命中时才浮现彩蛋入口；不附带任何说明文字。
    final unlock = q == kEasterEggUnlockQuery;
    if (matches.isEmpty && !unlock) {
      return _buildNoResultState(scheme, l10n);
    }
    return InkClip(
      child: SingleChildScrollView(
        controller: _searchScrollCtrl,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (unlock) ...[
              _buildEasterEggResultTile(scheme, l10n),
              if (matches.isNotEmpty) const SizedBox(height: 10),
            ],
            if (matches.isNotEmpty) ...[
              Text(
                l10n.settingsSearchMatchCount(count: matches.length),
                style: TextStyle(
                  fontSize: 11,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                ),
              ),
              const SizedBox(height: 8),
            ],
            for (final cat in SettingsCategory.values)
              if (cat.visible(devMode, downloadModule) &&
                  matches.any((e) => e.category == cat)) ...[
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: [
                      Icon(cat.icon, size: 13, color: scheme.primary),
                      const SizedBox(width: 6),
                      Text(
                        cat.label(l10n),
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: scheme.primary,
                        ),
                      ),
                    ],
                  ),
                ),
                for (final e in matches.where((e) => e.category == cat))
                  _buildSearchResultTile(scheme, e, q),
              ],
          ],
        ),
      ),
    );
  }

  /// 无命中且未解锁暗号时的空状态。
  Widget _buildNoResultState(ColorScheme scheme, AppLocalizations l10n) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            EtaIcons.search2None,
            size: 36,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
          ),
          const SizedBox(height: 8),
          Text(
            l10n.settingsSearchNoResult(query: _query),
            style: TextStyle(
              fontSize: 13,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ),
        ],
      ),
    );
  }

  /// 暗号命中的彩蛋入口：外观与普通搜索结果一致，但不附任何说明文字。
  Widget _buildEasterEggResultTile(ColorScheme scheme, AppLocalizations l10n) {
    return Material(
      color: scheme.error.withValues(alpha: 0.07),
      borderRadius: BorderRadius.circular(10),
      child: SStateLayer(
        borderRadius: BorderRadius.circular(10),
        hoverColor: scheme.onSurface.withValues(alpha: 0.05),
        onTap: () => showEasterEggGate(context, ref: ref),
        excludeFromSemantics: true,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(EtaIcons.alert, size: 17, color: scheme.error),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  l10n.settingsNeverTap,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              Icon(
                EtaIcons.rightSmall,
                size: 16,
                color: scheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool _searchMatch(_SearchEntry e, String q, AppLocalizations l10n) =>
      e.title.toLowerCase().contains(q) ||
      e.subtitle.toLowerCase().contains(q) ||
      e.category.label(l10n).toLowerCase().contains(q);

  Widget _buildSearchResultTile(ColorScheme scheme, _SearchEntry e, String q) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: scheme.primary.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(10),
        child: SStateLayer(
          borderRadius: BorderRadius.circular(10),
          hoverColor: scheme.onSurface.withValues(alpha: 0.05),
          onTap: () => _jumpToSearchEntry(e),
          excludeFromSemantics: true,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(e.icon, size: 17, color: scheme.primary),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text.rich(
                        TextSpan(
                          children: _highlight(e.title, q, scheme),
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: scheme.onSurface,
                          ),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (e.subtitle.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          e.subtitle,
                          style: TextStyle(
                            fontSize: 11,
                            color: scheme.onSurfaceVariant.withValues(
                              alpha: 0.7,
                            ),
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
                  ),
                ),
                Icon(
                  EtaIcons.rightSmall,
                  size: 16,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<InlineSpan> _highlight(String text, String q, ColorScheme scheme) {
    final lower = text.toLowerCase();
    final spans = <InlineSpan>[];
    var start = 0;
    while (true) {
      final idx = lower.indexOf(q, start);
      if (idx < 0) {
        spans.add(TextSpan(text: text.substring(start)));
        break;
      }
      if (idx > start) spans.add(TextSpan(text: text.substring(start, idx)));
      spans.add(
        TextSpan(
          text: text.substring(idx, idx + q.length),
          style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w700),
        ),
      );
      start = idx + q.length;
    }
    return spans;
  }
}
