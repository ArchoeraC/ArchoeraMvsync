// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../tag_text_rule_editor.dart';

/// 预设的保存 / 重命名 / 排序 / 删除 / 管理菜单交互（宿主只提供 UI 回调）。
extension _TagTextRuleEditorActions on TagTextRuleEditor {
  /// 弹出名称输入框（返回去空白后的名称；空/取消 → null）。[initial] 预填。
  Future<String?> _askPresetName(BuildContext context, String initial) async {
    final l10n = context.l10n;
    final controller = TextEditingController(text: initial);
    final result = await showDialog<String>(
      context: context,
      useRootNavigator: false,
      barrierColor: Colors.black.withValues(alpha: 0.5),
      builder: (dialogContext) => SDialog(
        title: l10n.tagEditorRulePresetSave,
        width: 360,
        actions: [
          SButton(
            label: l10n.commonCancel,
            variant: SButtonVariant.secondary,
            onPressed: () => Navigator.of(dialogContext).pop(),
          ),
          SButton(
            label: l10n.commonDone,
            variant: SButtonVariant.primary,
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
          ),
        ],
        child: SInput(
          controller: controller,
          hintText: l10n.tagEditorRulePresetName,
          autofocus: true,
          onSubmitted: (v) => Navigator.of(dialogContext).pop(v.trim()),
        ),
      ),
    );
    controller.dispose();
    final trimmed = result?.trim() ?? '';
    return trimmed.isEmpty ? null : trimmed;
  }

  /// 保存当前规则为自定义预设（同名覆盖；其余保留）。
  Future<void> _promptSavePreset(BuildContext context, WidgetRef ref) async {
    final name = await _askPresetName(context, '');
    if (name == null) return;
    final existing = ref
        .read(appPrefsProvider)
        .tagRuleCustomPresets
        .where((m) => m['name'] != name)
        .toList();
    ref.read(appPrefsProvider.notifier).setTagRuleCustomPresets([
      ...existing,
      TagTextRulePreset(
        id: 'custom:$name',
        customName: name,
        label: (_) => name,
        op: rule.op,
        find: rule.find.text,
        replace: rule.replace.text,
        affix: rule.affix.text,
        regex: rule.regex,
        caseSensitive: rule.caseSensitive,
      ).toStored(name),
    ]);
    if (context.mounted) toast(context.l10n.tagEditorRulePresetSaved);
  }

  /// 重命名自定义预设（就地保留顺序；与既有同名时合并为其一）。
  Future<void> _renamePreset(
    BuildContext context,
    WidgetRef ref,
    TagTextRulePreset preset,
  ) async {
    final oldName = preset.customName;
    if (oldName == null) return;
    final newName = await _askPresetName(context, oldName);
    if (newName == null || newName == oldName) return;
    final list = ref.read(appPrefsProvider).tagRuleCustomPresets;
    ref
        .read(appPrefsProvider.notifier)
        .setTagRuleCustomPresets(renamePresetEntry(list, oldName, newName));
    if (context.mounted) toast(context.l10n.tagEditorRulePresetSaved);
  }

  /// 上/下移动自定义预设（[delta] = -1 / +1）。
  void _movePreset(WidgetRef ref, int index, int delta) {
    final list = ref.read(appPrefsProvider).tagRuleCustomPresets;
    ref
        .read(appPrefsProvider.notifier)
        .setTagRuleCustomPresets(movePresetEntry(list, index, delta));
  }

  /// 删除指定自定义预设。
  void _deletePreset(WidgetRef ref, TagTextRulePreset preset) {
    final name = preset.customName;
    if (name == null) return;
    final list = ref
        .read(appPrefsProvider)
        .tagRuleCustomPresets
        .where((m) => m['name'] != name)
        .toList();
    ref.read(appPrefsProvider.notifier).setTagRuleCustomPresets(list);
  }

  /// 自定义预设的「⋯」管理菜单：重命名 / 上移 / 下移 / 删除。
  void _showPresetMenu(
    BuildContext context,
    WidgetRef ref,
    TagTextRulePreset preset,
    List<TagTextRulePreset> all,
    Offset position,
  ) {
    final name = preset.customName;
    if (name == null) return;
    final l10n = context.l10n;
    final idx = all.indexWhere((p) => p.customName == name);
    SContextMenu.show(
      context,
      position: position,
      items: [
        SContextMenuItem(
          label: l10n.tagEditorRulePresetRename,
          icon: EtaIcons.editOutline,
          onTap: () => _renamePreset(context, ref, preset),
        ),
        if (idx > 0)
          SContextMenuItem(
            label: l10n.tagEditorRulePresetMoveUp,
            icon: EtaIcons.upSmall,
            onTap: () => _movePreset(ref, idx, -1),
          ),
        if (idx >= 0 && idx < all.length - 1)
          SContextMenuItem(
            label: l10n.tagEditorRulePresetMoveDown,
            icon: EtaIcons.downSmall,
            onTap: () => _movePreset(ref, idx, 1),
          ),
        SContextMenuItem(
          label: l10n.tagEditorRulePresetDelete,
          icon: EtaIcons.deleteOutline,
          danger: true,
          onTap: () => _deletePreset(ref, preset),
        ),
      ],
    );
  }
}
