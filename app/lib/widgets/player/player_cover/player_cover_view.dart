// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../player_cover.dart';

/// 全屏播放器封面块（无状态；脉冲动画由页面持有，本组件只消费动画值）。
class PlayerCoverBlock extends ConsumerWidget {
  const PlayerCoverBlock({
    super.key,
    required this.size,
    required this.current,
    required this.hasContent,
    required this.title,
    required this.subtitle,
    required this.playing,
    required this.pulse,
    required this.beatStrength,
    required this.l10n,
    this.coverBoundaryKey,
    this.infoBoundaryKey,
  });

  final double size;
  final Track? current;
  final bool hasContent;
  final String? title;
  final String? subtitle;
  final bool playing;
  final Animation<double> pulse;
  final double beatStrength;
  final AppLocalizations l10n;

  /// 布局切换共享元素边界（可空：独立使用时不参与过渡）。
  final GlobalKey? coverBoundaryKey;
  final GlobalKey? infoBoundaryKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final coverStyle = ref.watch(
      appPrefsProvider.select((p) => p.playerCoverStyle),
    );
    final style = playerCoverStyleFor(coverStyle);
    final artwork = PlayerCoverArtwork(
      size: size,
      cover: current?.cover,
      colorScheme: colorScheme,
    );
    // 封面样式经注册表解析（声明式，不在消费组件内维护 switch）：
    // - normal：播放/暂停缩放与鼓点脉冲作用于整张封面；
    // - vinyl / cassette：外壳固定、仅内部封面呈现，不随节奏放大。
    Widget cover = style.build(
      context,
      PlayerCoverStyleContext(
        size: size,
        playing: playing,
        pulse: pulse,
        beatStrength: beatStrength,
        artwork: artwork,
        animDuration: (d) => animDuration(context, d),
      ),
    );
    Widget meta = _PlayerCoverMeta(
      hasContent: hasContent,
      title: title,
      subtitle: subtitle,
      l10n: l10n,
      theme: theme,
      colorScheme: colorScheme,
    );
    final coverKey = coverBoundaryKey;
    if (coverKey != null) {
      cover = PlayerSharedElementBoundary(
        kind: PlayerSharedElement.cover,
        boundaryKey: coverKey,
        child: cover,
      );
    }
    final infoKey = infoBoundaryKey;
    if (infoKey != null) {
      meta = PlayerSharedElementBoundary(
        kind: PlayerSharedElement.info,
        boundaryKey: infoKey,
        child: meta,
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [cover, const SizedBox(height: 20), meta],
    );
  }
}

class PlayerCoverArtwork extends StatelessWidget {
  const PlayerCoverArtwork({
    super.key,
    required this.size,
    required this.cover,
    required this.colorScheme,
  });

  final double size;
  final String? cover;
  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: colorScheme.primaryContainer.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.3),
            blurRadius: 32,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: CoverImage(
        cover: cover,
        width: size,
        height: size,
        radius: 24,
        iconSize: 110,
      ),
    );
  }
}

class _PlayerCoverMeta extends StatelessWidget {
  const _PlayerCoverMeta({
    required this.hasContent,
    required this.title,
    required this.subtitle,
    required this.l10n,
    required this.theme,
    required this.colorScheme,
  });

  final bool hasContent;
  final String? title;
  final String? subtitle;
  final AppLocalizations l10n;
  final ThemeData theme;
  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(
          hasContent
              ? (title ?? l10n.playerBarUntitled)
              : l10n.playerPageNotPlaying,
          style: theme.textTheme.titleLarge,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 6),
        Text(
          hasContent ? (subtitle ?? '') : l10n.playerPageLoadHint,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}


