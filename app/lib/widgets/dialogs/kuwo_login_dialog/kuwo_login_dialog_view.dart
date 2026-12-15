// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../kuwo_login_dialog.dart';

extension _KuwoLoginDialogView on _KuwoLoginDialogState {
  Widget _buildKuwoLoginDialog(BuildContext context) {
    final l10n = context.l10n;
    final qrBytes = _qrBytes;
    return QrLoginScaffold(
      onDismiss: () => Navigator.of(context).pop(),
      child: QrLoginCard(
        title: l10n.loginKuwoQrLogin,
        metrics: qrLoginCardMetrics,
        phase: _phase,
        qr: qrBytes == null
            ? null
            : Image.memory(
                Uint8List.fromList(qrBytes),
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
