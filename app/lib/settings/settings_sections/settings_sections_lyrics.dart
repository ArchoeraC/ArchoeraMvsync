// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../settings_sections.dart';

// ── 歌词 ──────────────────────────────────────────────────────────────

/// 歌词分类：播放器内歌词 / 播放条显示 / 歌词样式（字号、行高、配色）。
class LyricsSection extends ConsumerStatefulWidget {
  const LyricsSection({super.key});

  @override
  ConsumerState<LyricsSection> createState() => _LyricsSectionState();
}

class _LyricsSectionState extends ConsumerState<LyricsSection> {
  static const _lyricColorPresets = <int>[
    0xFFD0D3DA,
    0xFFE8EAF2,
    0xFFFF6B9D,
    0xFFFFB84D,
    0xFF4DDB9B,
    0xFF9AA1B5,
    0xFF5B8CFF,
  ];
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = context.l10n;
    final prefs = ref.watch(appPrefsProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildPlayerLyricsSection(l10n, prefs),
        const SizedBox(height: 20),
        _buildEngineSection(l10n, prefs),
        if (prefs.lyricEngine != 'simple') ...[
          const SizedBox(height: 20),
          _buildAmllWallSection(l10n, scheme, prefs),
        ],
        const SizedBox(height: 20),
        _buildStyleSection(scheme, l10n, prefs),
        const SizedBox(height: 20),
        _buildSourceOrderSection(l10n, prefs),
        const SizedBox(height: 20),
        _buildTtmlSection(l10n, prefs),
        const SizedBox(height: 20),
        _buildExcludeSection(l10n, prefs),
      ],
    );
  }
}
