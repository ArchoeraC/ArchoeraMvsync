// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../settings_sections.dart';

extension _AppearanceActions on _AppearanceSectionState {
  Future<void> _setWeatherEnabled(
    BuildContext context,
    AppLocalizations l10n,
    AppPrefsNotifier notifier,
    bool v,
  ) async {
    if (v &&
        !(await _confirmPrivacy(
          context,
          l10n,
          title: l10n.settingsWeatherPrivacyTitle,
          body: l10n.settingsWeatherPrivacyBody,
        ))) {
      return;
    }
    notifier.setWeatherEnabled(v);
  }

  Future<void> _setWeatherAutoLocate(
    BuildContext context,
    AppLocalizations l10n,
    AppPrefsNotifier notifier,
    bool v,
  ) async {
    if (v &&
        !(await _confirmPrivacy(
          context,
          l10n,
          title: l10n.settingsWeatherAutoLocateTitle,
          body: l10n.settingsWeatherAutoLocateBody,
        ))) {
      return;
    }
    notifier.setWeatherAutoLocate(v);
  }

  Future<void> _setWeatherLocateSource(
    BuildContext context,
    AppLocalizations l10n,
    AppPrefsNotifier notifier,
    String v,
  ) async {
    if (v == 'system' &&
        ref.read(appPrefsProvider).weatherLocateSource != 'system' &&
        !(await _confirmPrivacy(
          context,
          l10n,
          title: l10n.settingsWeatherLocateSystemTitle,
          body: l10n.settingsWeatherLocateSystemBody,
        ))) {
      return;
    }
    notifier.setWeatherLocateSource(v);
  }

  Future<bool> _confirmPrivacy(
    BuildContext context,
    AppLocalizations l10n, {
    required String title,
    required String body,
  }) async {
    final ok = await SDialog.show<bool>(
      context,
      title: title,
      description: body,
      child: const SizedBox.shrink(),
      actions: [
        SButton(
          label: l10n.commonCancel,
          variant: SButtonVariant.secondary,
          onPressed: () => Navigator.of(context).pop(false),
        ),
        SButton(
          label: l10n.settingsWeatherPrivacyEnable,
          variant: SButtonVariant.primary,
          onPressed: () => Navigator.of(context).pop(true),
        ),
      ],
    );
    return ok ?? false;
  }

  Future<void> _pickBackgroundImage() async {
    // 类型组标题会出现在系统文件对话框里，随界面语言本地化（非 const）。
    final typeGroup = XTypeGroup(
      label: context.l10n.settingsBackgroundImage,
      extensions: const ['png', 'jpg', 'jpeg', 'webp', 'bmp', 'gif'],
    );
    String? path;
    try {
      final file = await openFile(acceptedTypeGroups: [typeGroup]);
      path = file?.path;
    } catch (_) {
      // 文件选择器不可用时静默忽略（自用项目，无返回值不阻塞）
    }
    if (path == null || !mounted) return;
    ref.read(appPrefsProvider.notifier).setBackground(image: path);
  }

  Future<void> _pickAccent(
    ColorScheme scheme,
    int? accent,
    AppLocalizations l10n,
  ) async {
    final color = await showDialog<Color>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.5),
      builder: (_) => AccentPickerDialog(
        initial: accent == null ? scheme.primary : Color(accent),
        l10n: l10n,
      ),
    );
    if (color == null || !mounted) return;
    ref.read(appPrefsProvider.notifier).setAccent(color.toARGB32());
  }

  /// 编辑侧边栏自定义（导航项显示顺序 + 显示/隐藏）。
  Future<void> _editSidebar(BuildContext context, AppPrefs prefs) async {
    final l10n = context.l10n;
    final result = await SDialog.show<(List<String>, Set<String>)>(
      context,
      title: l10n.settingsSidebarCustomizeTitle,
      description: l10n.settingsSidebarCustomizeHint,
      width: 440,
      child: _SidebarCustomizeEditor(
        order: prefs.sidebarOrder,
        hidden: prefs.sidebarHiddenKeys,
      ),
    );
    if (result != null) {
      ref
          .read(appPrefsProvider.notifier)
          .setSidebarCustomize(order: result.$1, hidden: result.$2);
    }
  }
}
