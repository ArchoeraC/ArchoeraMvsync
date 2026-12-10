// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 扫码登录的二维码展示卡片与扫码状态（声明式）。
///
/// 四套扫码登录的二维码区完全同构：白色方卡 + 加载 / 错误 / 过期 / 已确认
/// 覆盖层 + 状态文案 + 刷新按钮。本文件把这些重复结构收拢为一个纯
/// [StatelessWidget]（[QrLoginQrSection]），平台只负责把自身状态机映射成
/// [QrLoginPhase] 与文案。
library;

import 'package:material_ui/material_ui.dart';

import 'package:archoera_mvsync/eta/icon/eta_icons.dart';

/// 二维码区的展示状态（与各平台状态机解耦）。
enum QrLoginPhase {
  /// 正在拉取二维码。
  loading,

  /// 无二维码也无错误（占位空白）。
  blank,

  /// 二维码不可用，展示错误与重试按钮。
  error,

  /// 二维码可扫 / 等待手机确认。
  waiting,

  /// 二维码已过期，叠加刷新层。
  expired,

  /// 手机已确认 / 登录成功，叠加成功层。
  confirmed,
}

/// 二维码方卡的尺寸与装饰参数（各平台按自身视觉规格覆盖）。
class QrLoginCardMetrics {
  const QrLoginCardMetrics({
    this.size = 300,
    this.padding = 20,
    this.radius = 20,
    this.qrSize = 260,
    this.overlayRadius = 12,
    this.hasShadow = true,
    this.errorIconSize = 48,
    this.errorActionGap = 16,
    this.statusHeight = 24,
  });

  /// 白色方卡边长。
  final double size;

  /// 方卡内边距。
  final double padding;

  /// 方卡圆角。
  final double radius;

  /// 二维码渲染边长（覆盖层与之一致）。
  final double qrSize;

  /// 过期 / 成功覆盖层圆角。
  final double overlayRadius;

  /// 方卡是否带投影。
  final bool hasShadow;

  /// 错误图标尺寸。
  final double errorIconSize;

  /// 错误文案与重试按钮的间距。
  final double errorActionGap;

  /// 状态文案行高（固定，避免状态切换抖动）。
  final double statusHeight;
}

/// 纯扫码卡默认规格（QM / 哔哩哔哩）。
const qrLoginCardMetrics = QrLoginCardMetrics();

/// tab 内扫码卡的紧凑规格（网易 / 酷狗）。
const qrLoginCompactMetrics = QrLoginCardMetrics(
  size: 280,
  padding: 16,
  radius: 16,
  qrSize: 248,
  hasShadow: false,
  errorIconSize: 44,
  errorActionGap: 14,
  statusHeight: 22,
);

/// 二维码区：白卡 + 状态内容 + 状态文案 + 可选刷新按钮。
class QrLoginQrSection extends StatelessWidget {
  const QrLoginQrSection({
    super.key,
    required this.metrics,
    required this.phase,
    required this.statusText,
    this.qr,
    this.errorMessage = '',
    this.onRefresh,
    this.refreshLabel = '',
    this.retryLabel = '',
    this.retryTonal = false,
    this.statusIsError = false,
    this.showRefresh = false,
    this.gapAfterQr = 12,
    this.refreshGap = 10,
  });

  /// 方卡尺寸 / 装饰规格。
  final QrLoginCardMetrics metrics;

  /// 当前展示状态。
  final QrLoginPhase phase;

  /// 状态文案。
  final String statusText;

  /// 二维码内容（[QrLoginPhase.waiting] / `expired` / `confirmed` 时使用）。
  final Widget? qr;

  /// 错误文案（[QrLoginPhase.error] 时使用）。
  final String errorMessage;

  /// 刷新 / 重试动作。
  final VoidCallback? onRefresh;

  /// 刷新按钮文案。
  final String refreshLabel;

  /// 错误态重试按钮文案。
  final String retryLabel;

  /// 错误态重试按钮是否使用 tonal 样式。
  final bool retryTonal;

  /// 状态文案是否用错误色（过期态）。
  final bool statusIsError;

  /// 是否展示底部刷新按钮。
  final bool showRefresh;

  /// 方卡与状态文案的间距。
  final double gapAfterQr;

  /// 状态文案与刷新按钮的间距。
  final double refreshGap;

  @override
  Widget build(BuildContext context) {
    final onRefresh = this.onRefresh;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        QrLoginQrPanel(
          metrics: metrics,
          phase: phase,
          qr: qr,
          errorMessage: errorMessage,
          onRefresh: onRefresh,
          refreshLabel: refreshLabel,
          retryLabel: retryLabel,
          retryTonal: retryTonal,
        ),
        SizedBox(height: gapAfterQr),
        QrLoginStatusLine(
          text: statusText,
          height: metrics.statusHeight,
          isError: statusIsError,
        ),
        if (showRefresh && onRefresh != null)
          Padding(
            padding: EdgeInsets.only(top: refreshGap),
            child: OutlinedButton.icon(
              onPressed: onRefresh,
              icon: const Icon(EtaIcons.refresh, size: 18),
              label: Text(refreshLabel),
            ),
          ),
      ],
    );
  }
}

/// 白色二维码方卡及其加载 / 错误 / 过期 / 已确认覆盖层。
class QrLoginQrPanel extends StatelessWidget {
  const QrLoginQrPanel({
    super.key,
    required this.metrics,
    required this.phase,
    this.qr,
    this.errorMessage = '',
    this.onRefresh,
    this.refreshLabel = '',
    this.retryLabel = '',
    this.retryTonal = false,
  });

  final QrLoginCardMetrics metrics;
  final QrLoginPhase phase;
  final Widget? qr;
  final String errorMessage;
  final VoidCallback? onRefresh;
  final String refreshLabel;
  final String retryLabel;
  final bool retryTonal;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: metrics.size,
      height: metrics.size,
      padding: EdgeInsets.all(metrics.padding),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(metrics.radius),
        boxShadow: metrics.hasShadow
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.25),
                  blurRadius: 24,
                  offset: const Offset(0, 10),
                ),
              ]
            : null,
      ),
      child: Center(child: _content(scheme)),
    );
  }

  Widget _content(ColorScheme scheme) => switch (phase) {
    QrLoginPhase.loading => const SizedBox(
      width: 28,
      height: 28,
      child: CircularProgressIndicator(strokeWidth: 2.5),
    ),
    QrLoginPhase.blank => const SizedBox.shrink(),
    QrLoginPhase.error => _error(scheme),
    QrLoginPhase.waiting ||
    QrLoginPhase.expired ||
    QrLoginPhase.confirmed => _qrStack(),
  };

  Widget _qrStack() {
    final onRefresh = this.onRefresh;
    return Stack(
      alignment: Alignment.center,
      children: [
        qr ?? const SizedBox.shrink(),
        if (phase == QrLoginPhase.expired)
          _overlay(
            FilledButton.icon(
              onPressed: onRefresh,
              icon: const Icon(EtaIcons.refresh, size: 18),
              label: Text(refreshLabel),
            ),
          ),
        if (phase == QrLoginPhase.confirmed)
          _overlay(
            const Icon(EtaIcons.checkCircle, size: 48, color: Colors.white),
          ),
      ],
    );
  }

  Widget _overlay(Widget child) => Container(
    width: metrics.qrSize,
    height: metrics.qrSize,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: 0.55),
      borderRadius: BorderRadius.circular(metrics.overlayRadius),
    ),
    child: child,
  );

  /// 错误状态（实体卡片内部）：图标 + 限行文本 + 重试按钮。
  Widget _error(ColorScheme scheme) {
    final onRefresh = this.onRefresh;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          EtaIcons.alertOutline,
          size: metrics.errorIconSize,
          color: scheme.error,
        ),
        const SizedBox(height: 12),
        Text(
          errorMessage,
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.black87, fontSize: 13),
          maxLines: 4,
          overflow: TextOverflow.ellipsis,
        ),
        SizedBox(height: metrics.errorActionGap),
        if (retryTonal)
          FilledButton.tonalIcon(
            onPressed: onRefresh,
            icon: const Icon(EtaIcons.refresh),
            label: Text(retryLabel),
          )
        else
          FilledButton.icon(
            onPressed: onRefresh,
            icon: const Icon(EtaIcons.refresh, size: 18),
            label: Text(retryLabel),
          ),
      ],
    );
  }
}

/// 固定高度的状态文案行（过期态用错误色）。
class QrLoginStatusLine extends StatelessWidget {
  const QrLoginStatusLine({
    super.key,
    required this.text,
    required this.height,
    this.isError = false,
  });

  final String text;
  final double height;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SizedBox(
      height: height,
      child: Center(
        child: Text(
          text,
          style: theme.textTheme.bodySmall?.copyWith(
            color: isError ? scheme.error : scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// 纯扫码卡片（无 tab）：标题 + 二维码区（QM / 哔哩哔哩）。
class QrLoginCard extends StatelessWidget {
  const QrLoginCard({
    super.key,
    required this.title,
    required this.metrics,
    required this.phase,
    required this.statusText,
    this.qr,
    this.errorMessage = '',
    this.onRefresh,
    this.refreshLabel = '',
    this.retryLabel = '',
    this.statusIsError = false,
    this.showRefresh = false,
  });

  final String title;
  final QrLoginCardMetrics metrics;
  final QrLoginPhase phase;
  final String statusText;
  final Widget? qr;
  final String errorMessage;
  final VoidCallback? onRefresh;
  final String refreshLabel;
  final String retryLabel;
  final bool statusIsError;
  final bool showRefresh;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      width: 320,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 12),
          QrLoginQrSection(
            metrics: metrics,
            phase: phase,
            statusText: statusText,
            qr: qr,
            errorMessage: errorMessage,
            onRefresh: onRefresh,
            refreshLabel: refreshLabel,
            retryLabel: retryLabel,
            statusIsError: statusIsError,
            showRefresh: showRefresh,
            gapAfterQr: 12,
            refreshGap: 10,
          ),
        ],
      ),
    );
  }
}
