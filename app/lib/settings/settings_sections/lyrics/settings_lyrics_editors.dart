// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../settings_sections.dart';

class _TtmlServerEditor extends StatefulWidget {
  const _TtmlServerEditor({required this.initial});

  final String initial;

  @override
  State<_TtmlServerEditor> createState() => _TtmlServerEditorState();
}

class _TtmlServerEditorState extends State<_TtmlServerEditor> {
  late final TextEditingController _ctrl = TextEditingController(
    text: widget.initial,
  );
  String? _error;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  /// 校验模板：必须同时包含 `%p` 与 `%s`；非法时置内联错误并返回 false。
  bool _validate(String value) {
    final t = value.trim();
    final ok = t.contains('%p') && t.contains('%s');
    setState(
      () => _error = ok ? null : context.l10n.settingsLyricTtmlServerInvalid,
    );
    return ok;
  }

  void _save() {
    final v = _ctrl.text.trim();
    if (!_validate(v)) return;
    Navigator.of(context).pop(v);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingEditorField(
          controller: _ctrl,
          autofocus: true,
          hintText: defaultAmllDbServer,
          errorText: _error,
          onSubmitted: (_) => _save(),
        ),
        const SizedBox(height: 16),
        SettingDialogActions(
          cancelLabel: l10n.commonCancel,
          saveLabel: l10n.commonSave,
          onSave: _save,
          leading: SButton(
            label: l10n.settingsRestoreDefault,
            variant: SButtonVariant.secondary,
            onPressed: () => setState(() {
              _ctrl.text = defaultAmllDbServer;
              _error = null;
            }),
          ),
        ),
      ],
    );
  }
}

/// 拖拽排序编辑器（固定高度 + 拖拽手柄；底部为重置/取消/保存）。
class _OrderEditor extends StatefulWidget {
  const _OrderEditor({
    required this.ids,
    required this.initial,
    required this.labelOf,
  });

  final List<String> ids;
  final List<String> initial;
  final String Function(String) labelOf;

  @override
  State<_OrderEditor> createState() => _OrderEditorState();
}

class _OrderEditorState extends State<_OrderEditor> {
  late List<String> _order = [...widget.initial];

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingReorderableList(
          itemCount: _order.length,
          heightCount: widget.ids.length,
          itemKey: (index) => ValueKey(_order[index]),
          labelOf: (index) => widget.labelOf(_order[index]),
          onReorderItem: (oldIndex, newIndex) => setState(() {
            final item = _order.removeAt(oldIndex);
            _order.insert(newIndex, item);
          }),
        ),
        const SizedBox(height: 16),
        SettingDialogActions(
          cancelLabel: l10n.commonCancel,
          saveLabel: l10n.commonSave,
          onSave: () => Navigator.of(context).pop(_order),
          leading: SButton(
            label: l10n.settingsLyricOrderReset,
            variant: SButtonVariant.secondary,
            onPressed: () => setState(() => _order = [...widget.ids]),
          ),
        ),
      ],
    );
  }
}

/// 歌词排除规则编辑器（关键词 / 正则两个页签）。
class _ExcludeRulesEditor extends StatefulWidget {
  const _ExcludeRulesEditor({
    required this.initialKeywords,
    required this.initialRegexes,
  });

  final List<String> initialKeywords;
  final List<String> initialRegexes;

  @override
  State<_ExcludeRulesEditor> createState() => _ExcludeRulesEditorState();
}

class _ExcludeRulesEditorState extends State<_ExcludeRulesEditor> {
  late final List<String> _keywords = [...widget.initialKeywords];
  late final List<String> _regexes = [...widget.initialRegexes];
  final _ctrl = TextEditingController();
  String _tab = 'keywords';

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _add() {
    final v = _ctrl.text.trim();
    if (v.isEmpty) return;
    final l10n = context.l10n;
    if (_tab == 'regex') {
      try {
        RegExp(v);
      } catch (_) {
        toast(l10n.settingsLyricExcludeInvalidRegex, type: ToastType.error);
        return;
      }
      if (_regexes.contains(v)) {
        toast(l10n.settingsLyricExcludeDuplicate, type: ToastType.warning);
        return;
      }
      setState(() {
        _regexes.add(v);
        _ctrl.clear();
      });
    } else {
      if (_keywords.contains(v)) {
        toast(l10n.settingsLyricExcludeDuplicate, type: ToastType.warning);
        return;
      }
      setState(() {
        _keywords.add(v);
        _ctrl.clear();
      });
    }
  }

  void _clearActive() {
    setState(() {
      if (_tab == 'regex') {
        _regexes.clear();
      } else {
        _keywords.clear();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final list = _tab == 'regex' ? _regexes : _keywords;
    final hint = _tab == 'regex'
        ? l10n.settingsLyricExcludeRegexHint
        : l10n.settingsLyricExcludeKeywordHint;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SSegmented<String>(
          options: [
            SSegmentedOption('keywords', l10n.settingsLyricExcludeTabKeywords),
            SSegmentedOption('regex', l10n.settingsLyricExcludeTabRegex),
          ],
          selected: _tab,
          onChanged: (v) => setState(() => _tab = v),
        ),
        const SizedBox(height: 12),
        Text(
          hint,
          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: SettingEditorField(
                controller: _ctrl,
                hintText: l10n.settingsLyricExcludePlaceholder,
                onSubmitted: (_) => _add(),
              ),
            ),
            const SizedBox(width: 8),
            SButton(label: l10n.settingsLyricExcludeAdd, onPressed: _add),
          ],
        ),
        const SizedBox(height: 14),
        if (list.isEmpty)
          Text(
            l10n.settingsLyricExcludeEmpty,
            style: TextStyle(
              fontSize: 12,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
            ),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (var i = 0; i < list.length; i++)
                _chip(list[i], () => setState(() => list.removeAt(i))),
            ],
          ),
        const SizedBox(height: 18),
        SettingDialogActions(
          cancelLabel: l10n.commonCancel,
          saveLabel: l10n.commonSave,
          onSave: () => Navigator.of(context).pop((_keywords, _regexes)),
          leading: SButton(
            label: l10n.settingsLyricExcludeClear,
            variant: SButtonVariant.secondary,
            onPressed: _clearActive,
          ),
        ),
      ],
    );
  }

  Widget _chip(String text, VoidCallback onDelete) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.only(left: 10, right: 4, top: 4, bottom: 4),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(text, style: const TextStyle(fontSize: 12.5)),
          const SizedBox(width: 4),
          SStateLayer(
            onTap: onDelete,
            borderRadius: BorderRadius.circular(100),
            stateColor: scheme.onSurfaceVariant,
            excludeFromSemantics: true,
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Icon(
                EtaIcons.close,
                size: 14,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
