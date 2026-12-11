// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../tag_editor_dialog.dart';

/// 弹窗视图：按加载 / 错误 / 表单三态构建 [SDialog]。
extension _TagEditorDialogView on _TagEditorDialogState {
  Widget _buildTagEditorDialog(BuildContext context) {
    final l10n = context.l10n;

    final Widget body;
    final List<Widget> actions;
    if (_loading) {
      body = _buildLoadingBody(l10n);
      actions = [_closeButton(context, l10n)];
    } else if (_error != null) {
      body = TagDialogNotice(message: _error ?? l10n.tagEditorLoadFailed);
      actions = [_closeButton(context, l10n)];
    } else {
      body = _buildForm(context, l10n);
      actions = [
        SButton(
          label: l10n.commonCancel,
          variant: SButtonVariant.secondary,
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
        ),
        SButton(
          label: l10n.tagEditorSave,
          variant: SButtonVariant.primary,
          loading: _saving,
          onPressed: _saving ? null : _save,
        ),
      ];
    }

    return SDialog(
      title: l10n.tagEditorTitle,
      width: tagEditorDialogWidth(context),
      actions: actions,
      child: body,
    );
  }

  SButton _closeButton(BuildContext context, AppLocalizations l10n) => SButton(
    label: l10n.commonClose,
    variant: SButtonVariant.secondary,
    onPressed: () => Navigator.of(context).pop(),
  );

  Widget _buildLoadingBody(AppLocalizations l10n) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 28),
      child: Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
            Text(l10n.tagEditorLoading, style: const TextStyle(fontSize: 13.5)),
          ],
        ),
      ),
    );
  }

  Widget _buildForm(BuildContext context, AppLocalizations l10n) {
    final scheme = Theme.of(context).colorScheme;
    return TagFormColumn(
      entries: [
        TagSectionEntry(_buildScrapeBar(l10n, scheme), gapAfter: 14),
        TagFieldEntry(
          label: l10n.tagEditorFieldTitle,
          child: SInput(controller: _title, clearable: true),
        ),
        TagFieldEntry(
          label: l10n.tagEditorFieldArtist,
          child: SInput(controller: _artist, clearable: true),
        ),
        TagFieldEntry(
          label: l10n.tagEditorBatchRules,
          child: _buildRuleEditor(l10n),
        ),
        ...tagSharedTextFieldEntries(fields: _fields, l10n: l10n),
        TagFieldEntry(
          label: l10n.tagEditorFieldTrackNumber,
          row: 1,
          child: SInput(
            controller: _trackNumber,
            keyboardType: TextInputType.number,
          ),
        ),
        TagFieldEntry(
          label: l10n.tagEditorFieldDiscNumber,
          row: 1,
          child: SInput(
            controller: _discNumber,
            keyboardType: TextInputType.number,
          ),
        ),
        TagFieldEntry(
          label: l10n.tagEditorFieldYear,
          row: 1,
          child: SInput(
            controller: _fields.year,
            keyboardType: TextInputType.number,
          ),
        ),
        TagFieldEntry(
          label: l10n.tagEditorFieldLyrics,
          child: TextField(
            controller: _lyrics,
            minLines: 3,
            maxLines: 8,
            style: const TextStyle(fontSize: 13.5),
            cursorColor: scheme.primary,
          ),
        ),
        TagFieldEntry(
          label: l10n.tagEditorFieldCover,
          child: TagCoverEditor(
            bytes: _cover.bytes,
            changeLabel: l10n.tagEditorCoverChange,
            onPickCover: _saving ? null : _pickCover,
            removeLabel: l10n.tagEditorCoverRemove,
            onRemoveCover: _saving ? null : _removeCover,
          ),
        ),
        if (widget.track.duration > 0)
          TagFieldEntry(
            label: l10n.tagEditorDuration,
            child: Text(
              formatMs(widget.track.duration),
              style: const TextStyle(fontSize: 13.5),
            ),
          ),
      ],
    );
  }

  /// 在线刮削按钮 + 说明文案。
  Widget _buildScrapeBar(AppLocalizations l10n, ColorScheme scheme) {
    return Row(
      children: [
        SButton(
          label: _scraping ? l10n.tagEditorScraping : l10n.tagEditorScrape,
          icon: EtaIcons.magic3,
          variant: SButtonVariant.secondary,
          loading: _scraping,
          onPressed: (_scraping || _saving) ? null : _scrape,
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            l10n.tagEditorScrapeHint,
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }

  /// 文本规则区：作用目标分段控件 + 规则编辑器 + 就地应用按钮。
  Widget _buildRuleEditor(AppLocalizations l10n) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SSegmented<int>(
            options: [
              SSegmentedOption(0, l10n.tagEditorFieldTitle),
              SSegmentedOption(1, l10n.tagEditorFieldArtist),
              SSegmentedOption(2, l10n.tagEditorRuleTargetBoth),
            ],
            selected: _ruleTarget,
            onChanged: _setRuleTarget,
          ),
        ),
        const SizedBox(height: 10),
        TagTextRuleEditor(
          rule: _rule,
          onOpChanged: _setRuleOp,
          onRegexChanged: _setRuleRegex,
          onCaseChanged: _setRuleCase,
          onPresetSelected: _applyPreset,
          previewInput: _ruleTarget == 1 ? _artist.text : _title.text,
          previewVars: _previewVars(),
        ),
        const SizedBox(height: 10),
        SButton(
          label: l10n.tagEditorRuleApply,
          icon: EtaIcons.editOutline,
          variant: SButtonVariant.secondary,
          onPressed: (_rule.active && !_saving) ? _applyRule : null,
        ),
      ],
    );
  }
}
