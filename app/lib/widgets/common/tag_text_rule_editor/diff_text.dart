// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../tag_text_rule_editor.dart';

/// 内联差异行：未变部分正常色，删除段（原值）删除线+错误色，
/// 新增段（结果）主色加粗。用于预览「首个样本」或列表的变换效果。
class TagTextDiffText extends StatelessWidget {
  const TagTextDiffText({super.key, required this.before, required this.after});

  final String before;
  final String after;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    const base = TextStyle(fontSize: 12.5);
    if (before == after) return Text(after, style: base);

    final diff = computeTextDiff(before, after);
    return Text.rich(
      TextSpan(
        children: [
          if (diff.prefix.isNotEmpty) TextSpan(text: diff.prefix),
          if (diff.removed.isNotEmpty)
            TextSpan(
              text: diff.removed,
              style: base.copyWith(
                color: scheme.error,
                decoration: TextDecoration.lineThrough,
              ),
            ),
          if (diff.added.isNotEmpty)
            TextSpan(
              text: diff.added,
              style: base.copyWith(
                color: scheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
          if (diff.suffix.isNotEmpty) TextSpan(text: diff.suffix),
        ],
      ),
      maxLines: 3,
    );
  }
}

/// 紧凑复选项（正则 / 区分大小写）。
class _RuleCheckbox extends StatelessWidget {
  const _RuleCheckbox({
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SStateLayer(
      onTap: () => onChanged(!value),
      borderRadius: BorderRadius.circular(8),
      stateColor: scheme.onSurface,
      excludeFromSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 28,
              height: 28,
              child: Checkbox(
                value: value,
                visualDensity: VisualDensity.compact,
                onChanged: (v) => onChanged(v ?? false),
              ),
            ),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}
