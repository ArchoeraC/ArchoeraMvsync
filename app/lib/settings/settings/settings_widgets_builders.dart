// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../settings_widgets.dart';

// 声明式设置构件：分区堆叠 / 统计条 / 图标徽章 / 字段小标题 / 拖拽排序列表 /
// 对话框按钮行 / 色板圆点 / 编辑输入框。
//
// 这些构件只描述布局与外观，数据（文案 / 颜色 / 数值 / 回调）由调用方以列表
// 或命名参数给出；各分类不再重复拼 `Padding` / `Column` / `SizedBox` 组合。

/// 设置分区纵向堆叠：仅在相邻分区之间插入 [gap]，首尾不加间距。
///
/// 各分类的 build 只需按顺序列出分区，不必在中间手写 `SizedBox(height: 20)`
/// （条件分区也能直接放进列表，间距自动补齐）。
class SettingSectionStack extends StatelessWidget {
  const SettingSectionStack({super.key, required this.children, this.gap = 20});

  final List<Widget> children;

  /// 相邻分区之间的纵向间距（默认 20，与设置页既有规格一致）。
  final double gap;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) SizedBox(height: gap),
          children[i],
        ],
      ],
    );
  }
}

/// 统计条单项：色点颜色 + 标签 + 数值。
typedef SettingStat = ({String label, Color color, int value});

/// 统计条：一行内换行排列的 [SettingStat] 列表（色点 + 「标签 数值」）。
class SettingStatStrip extends StatelessWidget {
  const SettingStatStrip({
    super.key,
    required this.stats,
    this.spacing = 14,
    this.runSpacing = 4,
  });

  final List<SettingStat> stats;
  final double spacing;
  final double runSpacing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Wrap(
      spacing: spacing,
      runSpacing: runSpacing,
      children: [
        for (final stat in stats)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: stat.color,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 5),
              Text(
                '${stat.label} ${stat.value}',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
      ],
    );
  }
}

/// 设置行左侧的图标徽章（34×34 圆角 9，底色为主色 10% 透明度）。
class SettingIconBadge extends StatelessWidget {
  const SettingIconBadge({super.key, required this.icon, required this.color});

  final IconData icon;

  /// 图标与底色共用的主色（禁用态传降透明度的颜色）。
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Icon(icon, size: 18, color: color),
    );
  }
}

/// 字段小标题：卡片分组内的字段名（与设置项标题区分，规格更小）。
class SettingFieldLabel extends StatelessWidget {
  const SettingFieldLabel({
    super.key,
    required this.text,
    this.topPadding = 12,
  });

  final String text;

  /// 标题上方留白（同一卡片内相邻字段按分组密度取 10 / 12）。
  final double topPadding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(14, topPadding, 14, 2),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: scheme.onSurface,
        ),
      ),
    );
  }
}

/// 可拖拽排序的卡片列表（固定行高 40 + 上下各 3 留白，共 46/行）。
///
/// 高度按 [heightCount] × 46 计算并夹在 [minHeight]~[maxHeight] 之间；每行由
/// [SettingReorderRow] 渲染（序号 + 标签 + 可选右侧控件 + 拖拽手柄）。
class SettingReorderableList extends StatelessWidget {
  const SettingReorderableList({
    super.key,
    required this.itemCount,
    required this.itemKey,
    required this.labelOf,
    required this.onReorderItem,
    this.trailingOf,
    this.mutedOf,
    this.heightCount,
    this.minHeight = 90,
    this.maxHeight = 320,
  });

  final int itemCount;

  /// 按行下标生成唯一 key（拖拽重排依赖它保持行状态）。
  final Key Function(int index) itemKey;

  final String Function(int index) labelOf;

  /// 标签与拖拽手柄之间的附加控件（如显示/隐藏开关）。
  final Widget? Function(int index)? trailingOf;

  /// 灰化标签的行（如侧边栏里被隐藏的导航项）。
  final bool Function(int index)? mutedOf;

  final void Function(int oldIndex, int newIndex) onReorderItem;

  /// 计算高度用的行数（默认等于 [itemCount]，行数与候选数可能不同时单独指定）。
  final int? heightCount;

  final double minHeight;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    final rows = heightCount ?? itemCount;
    return SizedBox(
      height: (rows * 46).clamp(minHeight, maxHeight).toDouble(),
      child: ReorderableListView.builder(
        buildDefaultDragHandles: false,
        padding: EdgeInsets.zero,
        itemCount: itemCount,
        onReorderItem: onReorderItem,
        itemBuilder: (context, index) => SettingReorderRow(
          key: itemKey(index),
          index: index,
          label: labelOf(index),
          muted: mutedOf?.call(index) ?? false,
          trailing: trailingOf?.call(index),
        ),
      ),
    );
  }
}

/// 排序列表的一行：序号 + 标签 + 可选右侧控件 + 拖拽手柄。
class SettingReorderRow extends StatelessWidget {
  const SettingReorderRow({
    super.key,
    required this.index,
    required this.label,
    this.trailing,
    this.muted = false,
  });

  final int index;
  final String label;
  final Widget? trailing;

  /// 灰化标签（0.45 透明度），用于「当前被隐藏」的条目。
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: scheme.outline.withValues(alpha: 0.3)),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 22,
              child: Text(
                '${index + 1}',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  color: muted
                      ? scheme.onSurface.withValues(alpha: 0.45)
                      : scheme.onSurface,
                ),
              ),
            ),
            ?trailing,
            ReorderableDragStartListener(
              index: index,
              child: Icon(
                EtaIcons.menu,
                size: 18,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 编辑对话框底部按钮行：可选左侧动作按钮 + 右对齐「取消 / 保存」。
///
/// [onCancel] 省略时直接关闭当前对话框（这些编辑器取消时不返回结果）。
class SettingDialogActions extends StatelessWidget {
  const SettingDialogActions({
    super.key,
    required this.cancelLabel,
    required this.saveLabel,
    required this.onSave,
    this.leading,
    this.onCancel,
  });

  final String cancelLabel;
  final String saveLabel;
  final VoidCallback onSave;

  /// 左侧动作按钮（恢复默认 / 重置 / 清空），与右侧保存区隔开。
  final Widget? leading;

  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        ?leading,
        const Spacer(),
        SButton(
          label: cancelLabel,
          variant: SButtonVariant.secondary,
          onPressed: onCancel ?? () => Navigator.of(context).pop(),
        ),
        const SizedBox(width: 10),
        SButton(label: saveLabel, onPressed: onSave),
      ],
    );
  }
}

/// 色板圆点：选中时描边 / 打勾，可选自定义图标（如「自定义颜色」取色器）。
class SettingSwatchCircle extends StatelessWidget {
  const SettingSwatchCircle({
    super.key,
    required this.color,
    required this.selected,
    this.size = 26,
    this.iconSize = 14,
    this.unselectedBorderColor = Colors.transparent,
    this.checkColor,
    this.icon,
    this.iconColor,
  });

  final Color color;
  final bool selected;
  final double size;

  /// 选中勾 / [icon] 的尺寸（默认 14，色板行内小圆点可传 12）。
  final double iconSize;

  /// 未选中时的描边色（默认透明；浅色板上通常传 outline 的弱化色）。
  final Color unselectedBorderColor;

  /// 选中勾的颜色（按底色亮度取黑 / 白，或主题 onPrimary）。
  final Color? checkColor;

  /// 替代勾的自定义图标（非 null 时忽略 [checkColor]）。
  final IconData? icon;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final icon = this.icon;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color,
        border: Border.all(
          color: selected ? scheme.onSurface : unselectedBorderColor,
          width: 2,
        ),
      ),
      child: icon != null
          ? Icon(icon, size: iconSize, color: iconColor)
          : (selected
                ? Icon(EtaIcons.check, size: iconSize, color: checkColor)
                : null),
    );
  }
}

/// 编辑对话框的密排输入框（字号 13、OutlineInputBorder、回车提交）。
class SettingEditorField extends StatelessWidget {
  const SettingEditorField({
    super.key,
    required this.controller,
    required this.hintText,
    this.errorText,
    this.autofocus = false,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final String hintText;
  final String? errorText;
  final bool autofocus;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      autofocus: autofocus,
      style: const TextStyle(fontSize: 13),
      decoration: InputDecoration(
        isDense: true,
        hintText: hintText,
        errorText: errorText,
        border: const OutlineInputBorder(),
      ),
      onSubmitted: onSubmitted,
    );
  }
}
