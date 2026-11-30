// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../settings_sections.dart';

// ── 外观 ──────────────────────────────────────────────────────────────

/// 外观分类：主题 / 主色 / 全局着色 / 外观风格（背景图）/ 布局 / 字体 /
/// 语言 / 非播放页封面圆角。
class AppearanceSection extends ConsumerStatefulWidget {
  const AppearanceSection({super.key});

  @override
  ConsumerState<AppearanceSection> createState() => _AppearanceSectionState();
}

class _AppearanceSectionState extends ConsumerState<AppearanceSection> {
  static const _accentPresets = <int?>[
    null,
    0xFF5B8CFF,
    0xFF9B8CFF,
    0xFFFF6B9D,
    0xFFFF6B61,
    0xFFFFA24D,
    0xFF4DDB9B,
    0xFF4DD8E0,
  ];

  static const _localeSystem = '__system__';

  /// 手动城市输入框（填写后不再进行 IP 定位）。
  final _cityCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _cityCtrl.text = ref.read(appPrefsProvider).weatherCity ?? '';
  }

  @override
  void dispose() {
    _cityCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = context.l10n;
    final themeMode = ref.watch(themeModeProvider);
    final prefs = ref.watch(appPrefsProvider);
    final notifier = ref.read(appPrefsProvider.notifier);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildThemeSection(l10n, themeMode),
        const SizedBox(height: 20),
        ..._buildAccentWidgets(scheme, l10n, prefs, notifier),
        const SizedBox(height: 20),
        ..._buildStyleWidgets(scheme, l10n, prefs, notifier),
        const SizedBox(height: 20),
        _buildWindowSection(l10n, prefs, notifier),
        const SizedBox(height: 20),
        _buildLayoutSection(l10n, prefs, notifier),
        const SizedBox(height: 20),
        _buildFontSection(l10n),
        const SizedBox(height: 20),
        _buildLanguageSection(scheme, l10n, prefs),
        const SizedBox(height: 20),
        _buildCoverSection(l10n, prefs, notifier),
        const SizedBox(height: 20),
        _buildWeatherSection(scheme, l10n, prefs, notifier),
      ],
    );
  }
}
