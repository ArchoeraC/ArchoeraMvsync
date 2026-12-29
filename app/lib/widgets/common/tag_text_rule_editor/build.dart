// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../tag_text_rule_editor.dart';

extension _TagTextRuleEditorView on TagTextRuleEditor {
  Widget _buildEditor(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final customPresets = ref
        .watch(appPrefsProvider)
        .tagRuleCustomPresets
        .map(TagTextRulePreset.fromStored)
        .toList(growable: false);
    // 监听三个输入控制器：输入即刷新预览（无需宿主 setState）。
    return ListenableBuilder(
      listenable: Listenable.merge([rule.find, rule.replace, rule.affix]),
      builder: (context, _) {
        final isAffix =
            rule.op == TagTextOp.prefix || rule.op == TagTextOp.suffix;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _PresetChips(
              customPresets: customPresets,
              onSelected: onPresetSelected,
              onSave: () => _promptSavePreset(context, ref),
              onMenu: (p, pos) =>
                  _showPresetMenu(context, ref, p, customPresets, pos),
            ),
            const SizedBox(height: 10),
            // 分段控件可能较宽（4 项 + 多语言标签）：横向可滚动防溢出。
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SSegmented<TagTextOp>(
                options: [
                  SSegmentedOption(TagTextOp.none, l10n.tagEditorBatchRuleNone),
                  SSegmentedOption(
                    TagTextOp.findReplace,
                    l10n.tagEditorBatchRuleFindReplace,
                  ),
                  SSegmentedOption(
                    TagTextOp.prefix,
                    l10n.tagEditorBatchRulePrefix,
                  ),
                  SSegmentedOption(
                    TagTextOp.suffix,
                    l10n.tagEditorBatchRuleSuffix,
                  ),
                ],
                selected: rule.op,
                onChanged: onOpChanged,
              ),
            ),
            if (rule.op == TagTextOp.findReplace) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: SInput(
                      controller: rule.find,
                      hintText: l10n.tagEditorBatchFindLabel,
                      clearable: true,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: SInput(
                      controller: rule.replace,
                      hintText: l10n.tagEditorBatchReplaceLabel,
                      clearable: true,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 16,
                children: [
                  _RuleCheckbox(
                    label: l10n.tagEditorRuleRegex,
                    value: rule.regex,
                    onChanged: onRegexChanged,
                  ),
                  _RuleCheckbox(
                    label: l10n.tagEditorRuleCaseSensitive,
                    value: rule.caseSensitive,
                    onChanged: onCaseChanged,
                  ),
                ],
              ),
            ] else if (isAffix) ...[
              const SizedBox(height: 8),
              SInput(
                controller: rule.affix,
                hintText: l10n.tagEditorBatchAffixLabel,
              ),
              const SizedBox(height: 6),
              Text(
                l10n.tagEditorBatchTokensHint,
                style: TextStyle(
                  fontSize: 11.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
            if (previewInput != null && previewVars != null && rule.active) ...[
              const SizedBox(height: 10),
              Text(
                l10n.tagEditorRulePreview,
                style: TextStyle(
                  fontSize: 11.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 4),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: scheme.onSurface.withValues(alpha: 0.04),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: TagTextDiffText(
                  before: previewInput!,
                  after: TagTextRuleSnapshot.of(rule)
                      .apply(previewInput!, previewVars!),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// 预设一键套用（内置 + 自定义 + 保存为预设）。
class _PresetChips extends StatelessWidget {
  const _PresetChips({
    required this.customPresets,
    required this.onSelected,
    required this.onSave,
    required this.onMenu,
  });

  final List<TagTextRulePreset> customPresets;
  final ValueChanged<TagTextRulePreset> onSelected;
  final VoidCallback onSave;

  /// 打开自定义预设的管理菜单（重命名/上移/下移/删除），参数为全局坐标。
  final void Function(TagTextRulePreset preset, Offset position) onMenu;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.tagEditorRulePresets,
          style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final p in tagTextRulePresets)
              SButton(
                label: p.label(l10n),
                size: SButtonSize.small,
                variant: SButtonVariant.ghost,
                onPressed: () => onSelected(p),
              ),
            for (final p in customPresets)
              _CustomPresetChip(
                preset: p,
                onSelected: onSelected,
                onMenu: (pos) => onMenu(p, pos),
              ),
            SButton(
              label: l10n.tagEditorRulePresetSave,
              size: SButtonSize.small,
              variant: SButtonVariant.secondary,
              icon: EtaIcons.editOutline,
              onPressed: onSave,
            ),
          ],
        ),
      ],
    );
  }
}

/// 自定义预设 chip：名称（点击套用）+「⋯」管理菜单（重命名/上移/下移/删除）。
class _CustomPresetChip extends StatelessWidget {
  const _CustomPresetChip({
    required this.preset,
    required this.onSelected,
    required this.onMenu,
  });

  final TagTextRulePreset preset;
  final ValueChanged<TagTextRulePreset> onSelected;

  /// 报告 ⋯ 按钮的全局坐标以弹出管理菜单。
  final ValueChanged<Offset> onMenu;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SButton(
          label: preset.label(l10n),
          size: SButtonSize.small,
          variant: SButtonVariant.ghost,
          onPressed: () => onSelected(preset),
        ),
        Tooltip(
          message: l10n.tagEditorRulePresets,
          child: SStateLayer(
            onTapDown: (d) => onMenu(d.globalPosition),
            borderRadius: BorderRadius.circular(8),
            stateColor: scheme.onSurfaceVariant,
            excludeFromSemantics: true,
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Icon(
                EtaIcons.dotsVertical,
                size: 15,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
