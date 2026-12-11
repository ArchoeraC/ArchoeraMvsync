// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 扫码登录页的共享外壳与卡片容器。
///
/// 四套扫码登录（QM / 网易 / 酷狗 / 哔哩哔哩）共用同一套「全屏毛玻璃 +
/// 居中卡片」外观，差异只在卡片尺寸、标题与二维码状态。本文件只负责
/// 外壳（背景 / 关闭手势）与卡片容器，各平台状态机留在各自对话框中。
library;

import 'package:material_ui/material_ui.dart';

import '../../common/glass_blur.dart';

/// 扫码登录页背景：全屏毛玻璃 + 半透明底 + SafeArea 居中滚动容器。
///
/// 点击背景调用 [onDismiss]（各平台自行决定 `pop` 的返回值）；卡片内的
/// 点击由内层手势拦截，不冒泡关闭。
class QrLoginScaffold extends StatelessWidget {
  const QrLoginScaffold({
    super.key,
    required this.onDismiss,
    required this.child,
  });

  /// 点击背景（卡片以外区域）时关闭页面的动作。
  final VoidCallback onDismiss;

  /// 居中的卡片内容。
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onDismiss,
      child: ClipRect(
        child: GlassBlur(
          sigma: 16,
          child: ColoredBox(
            color: scheme.surfaceContainerHigh.withValues(alpha: 0.8),
            child: SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {},
                    child: child,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 扫码登录卡片容器（网易 / 酷狗的 tab 式登录页）。
///
/// 实体卡片 + 标题 + 可选 tab 栏 + 内容；[width] 默认 360。
class QrLoginPanel extends StatelessWidget {
  const QrLoginPanel({
    super.key,
    required this.title,
    required this.child,
    this.tabs,
    this.width = 360,
  });

  /// 卡片标题（平台品牌标题）。
  final String title;

  /// 卡片内容。
  final Widget child;

  /// 可选 tab 栏（标题下方、内容上方）。
  final Widget? tabs;

  /// 卡片宽度。
  final double width;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tabs = this.tabs;
    return Container(
      width: width,
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 20),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.25),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          if (tabs != null) ...[
            const SizedBox(height: 16),
            tabs,
            const SizedBox(height: 20),
          ],
          child,
        ],
      ),
    );
  }
}
