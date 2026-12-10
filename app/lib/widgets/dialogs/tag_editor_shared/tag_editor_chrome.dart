// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../tag_editor_shared.dart';

/// 标签编辑弹窗宽度：大窗口下按比例放大（避免弹窗相对窗口显得过小）。
double tagEditorDialogWidth(BuildContext context) =>
    (MediaQuery.sizeOf(context).width * 0.52).clamp(560.0, 820.0);

/// 弹窗单行提示：警告图标 + 说明文字（读取失败 / 无可编辑曲目等）。
///
/// 出现此提示时两个弹窗都只保留「关闭」按钮，故提示本身不携带操作。
class TagDialogNotice extends StatelessWidget {
  const TagDialogNotice({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(EtaIcons.warningOutline, size: 18, color: scheme.error),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(fontSize: 13.5, color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}

/// 标签写入成功后触发一次增量扫描刷新曲库（扫描完成会重载列表）。
///
/// 刷新失败不影响保存 / 应用结果，故静默吞掉异常。
void refreshLibraryAfterTagEdit(WidgetRef ref) {
  try {
    unawaited(
      ref.read(libraryStoreProvider.notifier).startScan(incremental: true),
    );
  } catch (_) {
    // 刷新失败不影响保存结果。
  }
}
