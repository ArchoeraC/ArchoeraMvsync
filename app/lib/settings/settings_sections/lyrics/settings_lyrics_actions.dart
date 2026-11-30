// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../settings_sections.dart';

extension _LyricsActions on _LyricsSectionState {
  /// 编辑歌词来源回退顺序。
  Future<void> _editSourceOrder(BuildContext context, AppPrefs prefs) async {
    final l10n = context.l10n;
    final result = await _showOrderDialog(
      context,
      title: l10n.settingsLyricSourceOrder,
      hint: l10n.settingsLyricOrderHint,
      ids: lyricPlatforms,
      initial: prefs.lyricSourceOrder,
      labelOf: (id) => _platformLabel(l10n, id),
    );
    if (result != null) {
      ref.read(appPrefsProvider.notifier).setLyricSourceOrder(result);
    }
  }

  /// 编辑歌词格式优先级。
  Future<void> _editFormatOrder(BuildContext context, AppPrefs prefs) async {
    final l10n = context.l10n;
    final result = await _showOrderDialog(
      context,
      title: l10n.settingsLyricFormatOrder,
      hint: l10n.settingsLyricOrderHint,
      ids: lyricFormats,
      initial: prefs.lyricFormatOrder,
      labelOf: (id) => id.toUpperCase(),
    );
    if (result != null) {
      ref.read(appPrefsProvider.notifier).setLyricFormatOrder(result);
    }
  }

  /// 编辑歌词排除规则（关键词 / 正则）。
  Future<void> _editExclude(BuildContext context, AppPrefs prefs) async {
    final result = await _showExcludeDialog(
      context,
      initialKeywords: prefs.lyricExcludeKeywords,
      initialRegexes: prefs.lyricExcludeRegexes,
    );
    if (result != null) {
      ref
          .read(appPrefsProvider.notifier)
          .setLyricExclude(keywords: result.$1, regexes: result.$2);
    }
  }

  /// 编辑 AMLL DB 服务端模板（校验须同时含 `%p` 与 `%s`）。
  Future<void> _editTtmlServer(BuildContext context, AppPrefs prefs) async {
    final result = await _showTtmlServerDialog(
      context,
      initial: prefs.lyricAmllDbServer,
    );
    if (result != null) {
      ref.read(appPrefsProvider.notifier).setLyricTtml(server: result);
    }
  }

  /// 平台 id → 显示名。
  String _platformLabel(AppLocalizations l10n, String id) => switch (id) {
    'netease' => l10n.platformNetease,
    'qqmusic' => l10n.platformQQMusic,
    'kugou' => l10n.platformKugou,
    _ => id,
  };
}

/// 弹出「顺序编辑」对话框（来源 / 格式共用）。返回拖拽后的顺序，取消返回 null。
Future<List<String>?> _showOrderDialog(
  BuildContext context, {
  required String title,
  required String hint,
  required List<String> ids,
  required List<String> initial,
  required String Function(String) labelOf,
}) {
  return SDialog.show<List<String>>(
    context,
    title: title,
    description: hint,
    width: 440,
    child: _OrderEditor(ids: ids, initial: initial, labelOf: labelOf),
  );
}

/// 弹出「歌词排除规则」编辑对话框。返回（关键词, 正则），取消返回 null。
Future<(List<String>, List<String>)?> _showExcludeDialog(
  BuildContext context, {
  required List<String> initialKeywords,
  required List<String> initialRegexes,
}) {
  final l10n = context.l10n;
  return SDialog.show<(List<String>, List<String>)>(
    context,
    title: l10n.settingsLyricExcludeDialogTitle,
    description: l10n.settingsLyricExcludeDialogHint,
    width: 540,
    child: _ExcludeRulesEditor(
      initialKeywords: initialKeywords,
      initialRegexes: initialRegexes,
    ),
  );
}

/// 弹出「AMLL DB 服务端模板」编辑对话框。返回确认后的模板，取消返回 null。
Future<String?> _showTtmlServerDialog(
  BuildContext context, {
  required String initial,
}) {
  final l10n = context.l10n;
  return SDialog.show<String>(
    context,
    title: l10n.settingsLyricTtmlServerDialogTitle,
    description: l10n.settingsLyricTtmlServerHint,
    width: 560,
    child: _TtmlServerEditor(initial: initial),
  );
}
