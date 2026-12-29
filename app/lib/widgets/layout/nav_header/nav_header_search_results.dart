// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../nav_header.dart';

class _SourceDot extends StatelessWidget {
  const _SourceDot({required this.source});

  final String source;

  @override
  Widget build(BuildContext context) {
    final sp = sourcePlatform(source);
    final label = sp.badgeLabel;
    if (label.isEmpty) return const SizedBox.shrink();
    // 走音源注册表的徽标（label + 底色），避免这里再硬编码某一个平台的字与色。
    return Container(
      width: 16,
      height: 16,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: sp.badgeColor,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.w700,
          color: Colors.white,
        ),
      ),
    );
  }
}

/// 搜索面板的分类小标题（歌曲 / 歌手 / 专辑 / 歌单 / 热搜）。
class _SearchSectionTitle extends StatelessWidget {
  const _SearchSectionTitle({
    required this.icon,
    required this.title,
    this.bottom = 2,
  });

  final IconData icon;
  final String title;
  final double bottom;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(12, 8, 12, bottom),
      child: Row(
        children: [
          Icon(icon, size: 14, color: scheme.onSurfaceVariant),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 热搜条目（序号 + 关键词 + 热度分）。
class _HotSearchTile extends StatelessWidget {
  const _HotSearchTile({
    required this.item,
    required this.index,
    required this.onSearch,
  });

  final HotSearchItem item;
  final int index;
  final ValueChanged<String> onSearch;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SStateLayer(
      onTap: () => onSearch(item.keyword),
      stateColor: scheme.onSurface,
      excludeFromSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            SizedBox(
              width: 22,
              child: Text(
                '${index + 1}',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: index < 3
                      ? scheme.primary
                      : scheme.onSurfaceVariant.withValues(alpha: 0.55),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                item.keyword,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13),
              ),
            ),
            if (item.score != null)
              Text(
                '${item.score}',
                style: TextStyle(
                  fontSize: 11,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.4),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 建议歌曲条目（标题 + 歌手/专辑副标题，行内带平台角标）。
class _SuggestSongRow extends StatelessWidget {
  const _SuggestSongRow({required this.song, required this.onTap});

  final SuggestSongItem song;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final subtitle = [
      if (song.artist != null && song.artist!.isNotEmpty) song.artist!,
      if (song.album != null && song.album!.isNotEmpty) song.album!,
    ].join(' · ');
    return SStateLayer(
      onTap: onTap,
      stateColor: scheme.onSurface,
      excludeFromSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            Icon(
              EtaIcons.music,
              size: 14,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (sourcePlatform(song.source).suggestBadge) ...[
                        _SourceDot(source: song.source),
                        const SizedBox(width: 6),
                      ],
                      Flexible(
                        child: Text(
                          song.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                  if (subtitle.isNotEmpty)
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 建议歌手 / 专辑 / 歌单条目（图标 + 名称 + 副标题）。
class _SuggestSimpleRow extends StatelessWidget {
  const _SuggestSimpleRow({
    required this.item,
    required this.icon,
    required this.onPickArtist,
    required this.onPickAlbum,
    required this.onPickPlaylist,
  });

  final SuggestSimpleItem item;
  final IconData icon;
  final ValueChanged<SuggestSimpleItem> onPickArtist;
  final ValueChanged<SuggestSimpleItem> onPickAlbum;
  final ValueChanged<SuggestSimpleItem> onPickPlaylist;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final subtitle = item.subtitle?.trim() ?? '';
    final hasBadge = sourcePlatform(item.source).suggestBadge;
    final nameRow = Row(
      children: [
        if (hasBadge) ...[
          _SourceDot(source: item.source),
          const SizedBox(width: 6),
        ],
        Flexible(
          child: Text(
            item.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13),
          ),
        ),
      ],
    );
    final subtitleStyle = TextStyle(
      fontSize: 11.5,
      color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
    );
    return SStateLayer(
      onTap: () {
        switch (icon) {
          case EtaIcons.userOutline:
            onPickArtist(item);
          case EtaIcons.albumOutline:
            onPickAlbum(item);
          default:
            onPickPlaylist(item);
        }
      },
      stateColor: scheme.onSurface,
      excludeFromSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: LayoutBuilder(
          builder: (context, constraints) {
            // 窄面板：副标题折到名称下方并省略，避免右侧长副标题把行撑破。
            final narrow = constraints.maxWidth < 260;
            if (narrow) {
              return Row(
                children: [
                  Icon(
                    icon,
                    size: 14,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        nameRow,
                        if (subtitle.isNotEmpty)
                          Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: subtitleStyle,
                          ),
                      ],
                    ),
                  ),
                ],
              );
            }
            return Row(
              children: [
                Icon(
                  icon,
                  size: 14,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
                ),
                const SizedBox(width: 8),
                Expanded(child: nameRow),
                if (subtitle.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 96),
                    child: Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: subtitleStyle,
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}
