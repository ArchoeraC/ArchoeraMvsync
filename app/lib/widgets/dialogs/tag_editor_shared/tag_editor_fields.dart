// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../tag_editor_shared.dart';

/// 标签表单条目：一个带标签的字段行，或一块宿主自有内容。
///
/// 宿主的表单只声明条目列表（顺序即渲染顺序），字段行的标签样式与间距由
/// [TagFormColumn] 统一处理，两个弹窗因此只声明「有哪些行、顺序如何」。
sealed class TagFormEntry {
  const TagFormEntry({this.gapAfter = 12});

  /// 条目与下一个条目之间的纵向间距（最后一个条目同样生效，与旧实现的
  /// 字段行底部内边距保持一致）。
  final double gapAfter;
}

/// 带小号标签的字段行（可清除输入 / 数字输入 / 多行文本等均走这里）。
final class TagFieldEntry extends TagFormEntry {
  const TagFieldEntry({
    required this.label,
    required this.child,
    this.row = 0,
    super.gapAfter,
  });

  final String label;

  /// 字段控件（如 `SInput` / `TextField`）。
  final Widget child;

  /// 行分组号：非 0 且相邻的条目并排为一行，按 Expanded 均分宽度；
  /// 0 表示独占一行。单曲弹窗的音轨号 / 碟片号 / 年份即 `row: 1`。
  final int row;
}

/// 无标签的自定义区块（规则编辑器 / 封面控件 / 预览列表 / 进度条等）。
///
/// 内容原样放入，只由本条目负责与相邻条目之间的间距。
final class TagSectionEntry extends TagFormEntry {
  const TagSectionEntry(this.child, {super.gapAfter});

  final Widget child;
}

/// 声明式标签表单列：按 [entries] 顺序渲染，统一小号标签与纵向间距。
///
/// 宿主持有的差异（批量 vs 单曲、字段可编辑性）体现在条目列表本身，本构件
/// 不做任何平台 / 模式分支。
class TagFormColumn extends StatelessWidget {
  const TagFormColumn({super.key, required this.entries});

  final List<TagFormEntry> entries;

  @override
  Widget build(BuildContext context) {
    final children = <Widget>[];
    var index = 0;
    while (index < entries.length) {
      final entry = entries[index];
      switch (entry) {
        case TagFieldEntry(row: 0):
          children.add(
            _gapAfter(
              entry.gapAfter,
              _TagFieldRow(label: entry.label, child: entry.child),
            ),
          );
          index++;
        case TagFieldEntry(row: final row):
          // 收集相邻的同组字段，并排为等宽一行。
          final group = <TagFieldEntry>[entry];
          var next = index + 1;
          while (next < entries.length) {
            final candidate = entries[next];
            if (candidate is! TagFieldEntry || candidate.row != row) break;
            group.add(candidate);
            next++;
          }
          children.add(
            _gapAfter(
              group.last.gapAfter,
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < group.length; i++) ...[
                    if (i > 0) const SizedBox(width: 12),
                    Expanded(
                      child: _TagFieldRow(
                        label: group[i].label,
                        child: group[i].child,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
          index = next;
        case TagSectionEntry(child: final child, gapAfter: final gap):
          children.add(_gapAfter(gap, child));
          index++;
      }
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }

  /// 条目下方的间距；0 表示不留白（用于表单末尾的自定义区块）。
  static Widget _gapAfter(double gap, Widget child) => gap == 0
      ? child
      : Padding(
          padding: EdgeInsets.only(bottom: gap),
          child: child,
        );
}

/// 表单字段行：小号标签 + 控件（纵向排列）。
class _TagFieldRow extends StatelessWidget {
  const _TagFieldRow({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 6),
        child,
      ],
    );
  }
}

/// 单曲 / 批量弹窗共用的标签文本控制器组（专辑 / 专辑艺术家 / 作曲家 /
/// 流派 / 年份）。
///
/// 两个弹窗共用同一批字段与取值语义（去空白后为空即「未填写」；数字字段非法
/// 输入记为 0），因此控制器的创建与释放集中在这里，宿主只需在自己的
/// `dispose` 中调用一次 [dispose]。
class TagFieldControllers {
  final TextEditingController album = TextEditingController();
  final TextEditingController albumArtist = TextEditingController();
  final TextEditingController composer = TextEditingController();
  final TextEditingController genre = TextEditingController();
  final TextEditingController year = TextEditingController();

  /// 去空白并判空：空串视为「未填写」（批量补丁不覆盖该字段）。
  static String? trimmedOrNull(TextEditingController controller) {
    final value = controller.text.trim();
    return value.isEmpty ? null : value;
  }

  /// 数字字段解析：非法输入记为 0（与 `int.tryParse(...) ?? 0` 等价）。
  static int parseOrZero(TextEditingController controller) =>
      int.tryParse(controller.text.trim()) ?? 0;

  void dispose() {
    album.dispose();
    albumArtist.dispose();
    composer.dispose();
    genre.dispose();
    year.dispose();
  }
}

/// 共用文本字段声明：专辑 / 专辑艺术家 / 作曲家 / 流派。
///
/// 两个弹窗对这四行的标签、控件与顺序完全一致（可清除单行输入），故统一
/// 声明。年份不在此列：批量弹窗让它独占一行且固定宽度，单曲弹窗与音轨号 /
/// 碟片号同排，属宿主差异。
List<TagFormEntry> tagSharedTextFieldEntries({
  required TagFieldControllers fields,
  required AppLocalizations l10n,
}) => [
  TagFieldEntry(
    label: l10n.tagEditorFieldAlbum,
    child: SInput(controller: fields.album, clearable: true),
  ),
  TagFieldEntry(
    label: l10n.tagEditorFieldAlbumArtist,
    child: SInput(controller: fields.albumArtist, clearable: true),
  ),
  TagFieldEntry(
    label: l10n.tagEditorFieldComposer,
    child: SInput(controller: fields.composer, clearable: true),
  ),
  TagFieldEntry(
    label: l10n.tagEditorFieldGenre,
    child: SInput(controller: fields.genre, clearable: true),
  ),
];
