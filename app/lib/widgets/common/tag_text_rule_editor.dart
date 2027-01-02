// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 标签文本规则编辑控件（内置/自定义预设 + 查找替换 / 前后缀 + 正则/大小写
/// + 差异预览）。
///
/// 单曲编辑与批量编辑弹窗共用的控件：操作/选项变更经回调由宿主写回 [rule] 并
/// 经 `setState` 重建；输入内容变化经 [ListenableBuilder] 内部监听，实时刷新
/// 预览（内联高亮被删/新增片段）。自定义预设直接读写偏好（[appPrefsProvider]），
/// 因此两个宿主弹窗无需各自处理预设持久化。规则语义见
/// `services/scraper/tag_text_rule.dart`。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/generated/app_localizations.dart';
import '../../l10n/l10n.dart';
import '../../services/scraper/tag_text_rule.dart';
import '../../stores/app_prefs.dart';
import '../dialogs/s_context_menu.dart';
import '../dialogs/s_dialog.dart';
import '../player/s_controls.dart';
import 'press_feedback.dart';
import 'toast.dart';

import 'package:archoera_mvsync/eta/icon/eta_icons.dart';

part 'tag_text_rule_editor/models.dart';
part 'tag_text_rule_editor/actions.dart';
part 'tag_text_rule_editor/build.dart';
part 'tag_text_rule_editor/diff_text.dart';

class TagTextRuleEditor extends ConsumerWidget {
  const TagTextRuleEditor({
    super.key,
    required this.rule,
    required this.onOpChanged,
    required this.onRegexChanged,
    required this.onCaseChanged,
    required this.onPresetSelected,
    this.previewInput,
    this.previewVars,
  });

  final TagTextRuleControllers rule;
  final ValueChanged<TagTextOp> onOpChanged;
  final ValueChanged<bool> onRegexChanged;
  final ValueChanged<bool> onCaseChanged;
  final ValueChanged<TagTextRulePreset> onPresetSelected;

  /// 预览用样本（如首首曲目、当前编辑值）；null 则不展示预览。
  final String? previewInput;
  final Map<String, String>? previewVars;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      _buildEditor(context, ref);
}
