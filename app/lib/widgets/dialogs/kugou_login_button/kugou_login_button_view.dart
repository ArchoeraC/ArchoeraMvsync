// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../kugou_login_button.dart';

extension _KugouLoginButtonView on _KugouLoginButtonState {
  Widget _buildKugouLoginButton(BuildContext context) {
    final api = _api;
    return ListenableBuilder(
      listenable: api,
      builder: (context, _) {
        final theme = Theme.of(context);
        final l10n = context.l10n;
        final session = api.session;
        final nickname = session?.nickname;
        return PopupMenuButton<String>(
          tooltip: session == null
              ? l10n.loginKugouQrLogin(platform: l10n.brandKugou)
              : l10n.loginKugouSession(platform: l10n.brandKugou),
          // 性能模式：菜单直出，无淡入/弹出动效
          popUpAnimationStyle: noAnim(context)
              ? AnimationStyle.noAnimation
              : null,
          onSelected: (v) {
            if (v == 'login') _openLogin();
            if (v == 'logout') _logout();
          },
          itemBuilder: (context) => session == null
              ? [PopupMenuItem(value: 'login', child: Text(l10n.loginQrLogin))]
              : [
                  PopupMenuItem(
                    value: 'logout',
                    child: Text(
                      l10n.loginLogoutWithId(id: nickname ?? session.userid),
                    ),
                  ),
                ],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  session == null ? EtaIcons.userOutline : EtaIcons.user,
                  size: 20,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
                Text(
                  session == null
                      ? l10n.loginKugouLogin(platform: l10n.brandKugou)
                      : (nickname ??
                            l10n.loginKugouLoggedIn(platform: l10n.brandKugou)),
                  style: theme.textTheme.bodyMedium,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

extension _KgQrLoginDialogView on _KgQrLoginDialogState {
  Widget _buildKgQrLoginDialog(BuildContext context) {
    final l10n = context.l10n;
    // 全屏毛玻璃背景 + 居中登录卡片（tab：扫码 / 手机号 / 邮箱）；
    // 点击卡片以外任意处直接关闭（无关闭键）。
    return QrLoginScaffold(
      onDismiss: () => Navigator.of(context).pop(false),
      child: QrLoginPanel(
        title: l10n.loginTitleBrand(platform: l10n.brandKugou),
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
    final key = _key;
    return QrLoginQrSection(
      metrics: qrLoginCompactMetrics,
      phase: _loadingKey
          ? QrLoginPhase.loading
          : key != null
          ? QrLoginPhase.waiting
          : QrLoginPhase.error,
      qr: key == null
          ? null
          : QrImageView(data: '$kgQrLoginPage?qrcode=$key', size: 248),
      errorMessage: _error,
      onRefresh: _initQr,
      refreshLabel: l10n.loginRegenerate,
      retryLabel: l10n.loginRegenerate,
      retryTonal: true,
      statusText: _statusText(l10n),
      showRefresh: !_loadingKey && key != null && _status != 0,
      gapAfterQr: 16,
      refreshGap: 12,
    );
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
      emailIcon: EtaIcons.userOutline,
      busy: _emailBusy,
      error: _emailError,
      onSubmit: _emailLogin,
    );
  }
}
