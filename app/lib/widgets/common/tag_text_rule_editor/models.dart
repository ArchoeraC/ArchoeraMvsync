// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../tag_text_rule_editor.dart';

/// 常用规则预设（内置或用户自定义）。
class TagTextRulePreset {
  const TagTextRulePreset({
    required this.id,
    required this.label,
    required this.op,
    this.find = '',
    this.replace = '',
    this.affix = '',
    this.regex = false,
    this.caseSensitive = true,
    this.customName,
  });

  /// 由偏好里保存的映射还原（自定义预设）。
  factory TagTextRulePreset.fromStored(Map<String, dynamic> m) {
    final name = (m['name'] as String?) ?? '';
    return TagTextRulePreset(
      id: 'custom:$name',
      customName: name,
      label: (_) => name,
      op: TagTextOp.values.firstWhere(
        (o) => o.name == m['op'],
        orElse: () => TagTextOp.none,
      ),
      find: (m['find'] as String?) ?? '',
      replace: (m['replace'] as String?) ?? '',
      affix: (m['affix'] as String?) ?? '',
      regex: m['regex'] as bool? ?? false,
      caseSensitive: m['caseSensitive'] as bool? ?? true,
    );
  }

  final String id;
  final String Function(AppLocalizations l10n) label;
  final TagTextOp op;
  final String find;
  final String replace;
  final String affix;
  final bool regex;
  final bool caseSensitive;

  /// 自定义预设的名称（内置预设为 null）。
  final String? customName;

  TagTextRuleSnapshot get snapshot => TagTextRuleSnapshot(
    op: op,
    find: find,
    replace: replace,
    affix: affix,
    regex: regex,
    caseSensitive: caseSensitive,
  );

  /// 序列化为偏好存储映射。
  Map<String, dynamic> toStored(String name) => {
    'name': name,
    'op': op.name,
    'find': find,
    'replace': replace,
    'affix': affix,
    'regex': regex,
    'caseSensitive': caseSensitive,
  };
}

/// 内置预设列表（顺序即展示顺序）。
final List<TagTextRulePreset> tagTextRulePresets = [
  TagTextRulePreset(
    id: 'trim',
    label: (l) => l.tagEditorRulePresetTrim,
    op: TagTextOp.findReplace,
    find: r'^\s+|\s+$',
    regex: true,
  ),
  TagTextRulePreset(
    id: 'stripBrackets',
    label: (l) => l.tagEditorRulePresetStripBrackets,
    op: TagTextOp.findReplace,
    find: r'\s*[\(（\[【].*?[\)）\]】]\s*$',
    regex: true,
  ),
  TagTextRulePreset(
    id: 'stripLive',
    label: (l) => l.tagEditorRulePresetStripLive,
    op: TagTextOp.findReplace,
    find: r'\s*[\(（]\s*live\s*[\)）]',
    regex: true,
    caseSensitive: false,
  ),
  TagTextRulePreset(
    id: 'stripFeat',
    label: (l) => l.tagEditorRulePresetStripFeat,
    op: TagTextOp.findReplace,
    find: r'[\s(（]+(feat\.|ft\.|featuring).*$',
    regex: true,
    caseSensitive: false,
  ),
  TagTextRulePreset(
    id: 'indexSuffix',
    label: (l) => l.tagEditorRulePresetIndexSuffix,
    op: TagTextOp.suffix,
    affix: ' [index]',
  ),
];
