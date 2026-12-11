// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../netease_login_dialog.dart';

extension _NeteaseLoginDialogView on _NeteaseLoginDialogState {
  Widget _buildNeteaseLoginDialog(BuildContext context) {
    final l10n = context.l10n;
    // 全屏毛玻璃背景 + 居中登录卡片；点击卡片以外任意处直接关闭（无关闭键）。
    return QrLoginScaffold(
      onDismiss: () => Navigator.of(context).pop(),
      child: QrLoginPanel(
        title: l10n.loginTitleBrand(platform: l10n.brandNetease),
        tabs: QrLoginTabBar(selected: _tab, onSelected: _switchTab),
        // 切换方式：**全部隐藏再显示**（对齐 WebWord 登录窗）。
        child: QrLoginTabTransition(
          switching: _switching,
          child: switch (_displayTab) {
            0 => _qrTab(l10n),
            1 => _phoneTab(),
            _ => _emailTab(),
          },
        ),
      ),
    );
  }

  // ── 扫码 tab ──────────────────────────────────────────────────────
  Widget _qrTab(AppLocalizations l10n) {
    return QrLoginQrSection(
      metrics: qrLoginCompactMetrics,
      phase: _phase,
      qr: QrImageView(data: _qrUrl, size: 248, backgroundColor: Colors.white),
      errorMessage: _error,
      onRefresh: _createQr,
      refreshLabel: l10n.loginRefreshQr,
      retryLabel: l10n.commonRetry,
      statusText: _confirmed
          ? l10n.loginSuccess
          : _expired
          ? l10n.loginQrExpired
          : _status.isEmpty
          ? l10n.loginFetchingQr
          : _status,
      statusIsError: _expired,
      showRefresh: !_loading && _error.isEmpty && !_expired && !_confirmed,
      gapAfterQr: 16,
      refreshGap: 12,
    );
  }

  QrLoginPhase get _phase {
    if (_loading) return QrLoginPhase.loading;
    if (_error.isNotEmpty) return QrLoginPhase.error;
    if (_confirmed) return QrLoginPhase.confirmed;
    if (_expired) return QrLoginPhase.expired;
    return QrLoginPhase.waiting;
  }

  // ── 手机号 tab ────────────────────────────────────────────────────
  Widget _phoneTab() {
    return QrLoginPhoneTab(
      phoneController: _phoneCtrl,
      codeController: _codeCtrl,
      busy: _phoneBusy,
      countdown: _codeCountdown,
      error: _phoneError,
      onSendCode: _sendCode,
      onSubmit: _phoneLogin,
    );
  }

  // ── 邮箱 tab ──────────────────────────────────────────────────────
  Widget _emailTab() {
    return QrLoginEmailTab(
      emailController: _emailCtrl,
      passwordController: _passCtrl,
      emailIcon: EtaIcons.messageOutline,
      busy: _emailBusy,
      error: _emailError,
      onSubmit: _emailLogin,
    );
  }
}
