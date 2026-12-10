// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../qqmusic_login_dialog.dart';

extension _QqMusicLoginDialogView on _QqMusicLoginDialogState {
  Widget _buildQqMusicLoginDialog(BuildContext context) {
    final l10n = context.l10n;
    final qrBytes = _qrBytes;
    // 全屏毛玻璃 + 居中实体化二维码卡片（对齐 netease/kugou 登录样式）。
    return QrLoginScaffold(
      onDismiss: () => Navigator.of(context).pop(),
      child: QrLoginCard(
        title: l10n.loginQqQrLogin,
        metrics: qrLoginCardMetrics,
        phase: _phase,
        qr: qrBytes == null
            ? null
            : Image.memory(
                qrBytes,
                width: 260,
                height: 260,
                fit: BoxFit.contain,
              ),
        errorMessage: _error,
        onRefresh: _createQr,
        refreshLabel: l10n.loginRefreshQr,
        retryLabel: l10n.commonRetry,
        statusText: _statusText(l10n),
        statusIsError: _expired,
        showRefresh: !_loading && !_confirmed && !_expired && qrBytes != null,
      ),
    );
  }

  /// 状态机 → 二维码区展示状态。
  QrLoginPhase get _phase {
    if (_loading) return QrLoginPhase.loading;
    if (_error.isNotEmpty && _qrBytes == null) return QrLoginPhase.error;
    if (_qrBytes == null) return QrLoginPhase.blank;
    if (_confirmed) return QrLoginPhase.confirmed;
    if (_expired) return QrLoginPhase.expired;
    return QrLoginPhase.waiting;
  }
}
