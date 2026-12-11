// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../tag_editor_shared.dart';

/// 封面草稿：编辑中的二进制 / MIME 与「是否改动」标记。
///
/// 单曲弹窗用它承载「读取到的原封面 → 用户替换 / 移除 / 刮削覆盖」的全过程；
/// 批量弹窗只用 [bytes] / [mime]（其封面语义由封面模式决定，不区分 dirty）。
/// 宿主须在 `setState` 内调用各方法，本类自身不触发重建。
class TagCoverDraft {
  Uint8List? bytes;

  /// 如 `image/jpeg`；无封面时为空串。
  String mime = '';

  /// 是否被用户 / 刮削结果改动（决定写入时是否覆盖封面字段）。
  bool dirty = false;

  /// 载入已有封面并清除改动标记（读取标签 / 重新载入表单时）。
  void adopt(Uint8List? bytes, String mime) {
    this.bytes = bytes;
    this.mime = mime;
    dirty = false;
  }

  /// 换上新的封面并标记改动（选择文件 / 刮削命中）。
  void replace(Uint8List bytes, String mime) {
    this.bytes = bytes;
    this.mime = mime;
    dirty = true;
  }

  /// 移除封面并标记改动（保存后由写入端清除文件封面）。
  void clear() {
    bytes = null;
    mime = '';
    dirty = true;
  }
}

/// 用户选择的封面图片（字节 + 按扩展名推断的 MIME）。
class TagCoverPick {
  const TagCoverPick({required this.bytes, required this.mime});

  final Uint8List bytes;
  final String mime;
}

/// 打开文件选择器让用户挑一张封面图；取消或选择器不可用时返回 null。
///
/// 禁用态（应用 / 保存进行中）由宿主决定：宿主不响应按钮即可，本函数只负责
/// 选择与读取。
Future<TagCoverPick?> pickTagCover() async {
  XFile? file;
  try {
    file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: 'Image',
          extensions: ['jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp'],
        ),
      ],
    );
  } catch (_) {
    // 文件选择器不可用时静默忽略。
    return null;
  }
  if (file == null) return null;
  final bytes = await file.readAsBytes();
  return TagCoverPick(bytes: bytes, mime: tagCoverMimeForName(file.name));
}

/// 按扩展名推断封面 MIME（未识别时为 `application/octet-stream`）。
String tagCoverMimeForName(String name) {
  final dot = name.lastIndexOf('.');
  final ext = dot >= 0 ? name.substring(dot + 1).toLowerCase() : '';
  return switch (ext) {
    'jpg' || 'jpeg' => 'image/jpeg',
    'png' => 'image/png',
    'webp' => 'image/webp',
    'gif' => 'image/gif',
    'bmp' => 'image/bmp',
    _ => 'application/octet-stream',
  };
}

/// 封面区尺寸参数（批量弹窗比单曲弹窗小一号，且按钮需与分段控件对齐）。
class TagCoverMetrics {
  const TagCoverMetrics({
    this.previewSize = 96,
    this.previewIconSize = 32,
    this.actionsTopPadding = 0,
  });

  /// 预览方框边长。
  final double previewSize;

  /// 空封面占位图标尺寸。
  final double previewIconSize;

  /// 「更换封面」按钮相对预览图的顶部留白。
  final double actionsTopPadding;
}

/// 封面编辑区：预览方框 + 更换（可选移除）按钮。
///
/// 是否展示移除按钮由 [removeLabel] 决定，按钮可用性由回调是否为 null 决定
/// （宿主据此表达「保存 / 应用进行中」的禁用态）。
class TagCoverEditor extends StatelessWidget {
  const TagCoverEditor({
    super.key,
    required this.bytes,
    required this.changeLabel,
    required this.onPickCover,
    this.removeLabel,
    this.onRemoveCover,
    this.metrics = const TagCoverMetrics(),
  });

  /// 当前编辑中的封面（null = 无封面）。
  final Uint8List? bytes;

  final String changeLabel;

  /// null = 禁用更换。
  final VoidCallback? onPickCover;

  /// 移除按钮文案；null = 不展示移除按钮。
  final String? removeLabel;

  /// null = 禁用移除。
  final VoidCallback? onRemoveCover;

  final TagCoverMetrics metrics;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bytes = this.bytes;
    final removeLabel = this.removeLabel;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Container(
            width: metrics.previewSize,
            height: metrics.previewSize,
            color: scheme.surfaceContainerHighest,
            child: bytes != null
                ? Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true)
                : Icon(
                    EtaIcons.picOutline,
                    size: metrics.previewIconSize,
                    color: scheme.onSurfaceVariant,
                  ),
          ),
        ),
        const SizedBox(width: 14),
        Padding(
          padding: EdgeInsets.only(top: metrics.actionsTopPadding),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SButton(
                label: changeLabel,
                icon: EtaIcons.picOutline,
                onPressed: onPickCover,
              ),
              if (bytes != null && removeLabel != null) ...[
                const SizedBox(height: 8),
                SButton(
                  label: removeLabel,
                  icon: EtaIcons.deleteOutline,
                  variant: SButtonVariant.ghost,
                  onPressed: onRemoveCover,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
