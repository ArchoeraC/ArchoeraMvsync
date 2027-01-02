// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../nav_header.dart';

/// 搜索历史区（标题 + 「清空」+ 词条 Wrap），仅在历史非空时由面板构建。
class _SearchHistorySection extends StatelessWidget {
  const _SearchHistorySection({
    required this.history,
    required this.onSearch,
    required this.onRemove,
    required this.onClear,
  });

  final List<String> history;
  final ValueChanged<String> onSearch;
  final ValueChanged<String> onRemove;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 4, 2),
          child: Row(
            children: [
              Icon(EtaIcons.history, size: 15, color: scheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  l10n.searchHistory,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              SStateLayer(
                onTap: onClear,
                borderRadius: BorderRadius.circular(6),
                stateColor: scheme.primary,
                excludeFromSemantics: true,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  child: Text(
                    l10n.searchHistoryClear,
                    style: TextStyle(fontSize: 11.5, color: scheme.primary),
                  ),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
          child: LayoutBuilder(
            builder: (context, constraints) {
              // 面板被收窄时（竖屏/紧凑）词条芯片宽度随面板收缩，避免横向溢出。
              // 芯片自身还有左内边距 10 + 删除按钮 24，扣掉后整枚芯片不超行宽。
              final maxChipWidth = (constraints.maxWidth - 34).clamp(
                48.0,
                180.0,
              );
              return Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final word in history)
                    _HistoryChip(
                      word: word,
                      maxWidth: maxChipWidth,
                      onSearch: onSearch,
                      onRemove: onRemove,
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

class _HistoryChip extends StatelessWidget {
  const _HistoryChip({
    required this.word,
    required this.maxWidth,
    required this.onSearch,
    required this.onRemove,
  });

  final String word;
  final double maxWidth;
  final ValueChanged<String> onSearch;
  final ValueChanged<String> onRemove;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.onSurface.withValues(alpha: 0.06),
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SStateLayer(
            onTap: () => onSearch(word),
            borderRadius: BorderRadius.circular(14),
            stateColor: scheme.onSurface,
            excludeFromSemantics: true,
            child: Padding(
              padding: const EdgeInsets.only(left: 10, top: 5, bottom: 5),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxWidth),
                child: Text(
                  word,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
            ),
          ),
          SStateLayer(
            onTap: () => onRemove(word),
            borderRadius: BorderRadius.circular(14),
            stateColor: scheme.onSurfaceVariant,
            excludeFromSemantics: true,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
              child: Icon(
                EtaIcons.close,
                size: 12,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
