// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Bilibili 扫码登录对话框。
///
/// 二维码 URL 由官方 passport 接口生成；用户用哔哩哔哩手机客户端扫码并确认。
/// 登录成功前不关闭弹窗，成功后再用 nav 核实身份。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../apis/bilibili/core/types.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../l10n/l10n.dart';
import '../../services/log/log.dart';
import '../../stores/providers.dart';
import '../common/qr_image_view.dart';
import '../common/toast.dart';
import 'login_risk_notice.dart';
import 'qr_login/qr_login.dart';

Future<bool?> showBilibiliLoginDialog(BuildContext context) async {
  if (!await showLoginRiskNotice(context)) return false;
  if (!context.mounted) return false;
  return showDialog<bool?>(
    context: context,
    barrierColor: Colors.transparent,
    barrierDismissible: true,
    builder: (_) => const _BilibiliLoginDialog(),
  );
}

class _BilibiliLoginDialog extends ConsumerStatefulWidget {
  const _BilibiliLoginDialog();

  @override
  ConsumerState<_BilibiliLoginDialog> createState() =>
      _BilibiliLoginDialogState();
}

class _BilibiliLoginDialogState extends ConsumerState<_BilibiliLoginDialog> {
  Timer? _poll;
  String _key = '';
  String _url = '';
  bool _loading = true;
  bool _checking = false;
  bool _expired = false;
  bool _confirmed = false;
  String _error = '';
  String _hint = '';

  @override
  void initState() {
    super.initState();
    _createQr();
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _createQr() async {
    setState(() {
      _loading = true;
      _expired = false;
      _confirmed = false;
      _error = '';
      _hint = '';
      _key = '';
      _url = '';
    });
    _poll?.cancel();
    try {
      final challenge = await ref.read(bilibiliApiProvider).qrGenerate();
      if (!mounted) return;
      setState(() {
        _key = challenge.key;
        _url = challenge.url;
        _loading = false;
      });
      _poll = Timer.periodic(const Duration(seconds: 2), (_) => _check());
      unawaited(_check());
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  Future<void> _check() async {
    if (_key.isEmpty || _confirmed || _expired || _checking) return;
    _checking = true;
    try {
      final state = await ref.read(bilibiliApiProvider).qrPoll(_key);
      if (!mounted) return;
      switch (state) {
        case BilibiliQrState.signedIn:
          _poll?.cancel();
          setState(() => _confirmed = true);
          Navigator.of(context).pop(true);
          toast(context.l10n.loginSuccess);
        case BilibiliQrState.expired:
          _poll?.cancel();
          setState(() {
            _expired = true;
            _error = context.l10n.loginQrExpiredRegenerate;
          });
        case BilibiliQrState.scanned:
          setState(() => _hint = context.l10n.loginWaitingConfirm);
        case BilibiliQrState.waiting:
          setState(() => _hint = context.l10n.loginBilibiliScanHint);
      }
    } catch (e) {
      Log.e('bilibili', 'check login error: $e');
      if (mounted) setState(() => _hint = '${context.l10n.loginFailed}: $e');
    } finally {
      _checking = false;
    }
  }

  String _statusText(AppLocalizations l10n) {
    if (_loading) return l10n.loginFetchingQr;
    if (_expired) return l10n.loginQrExpired;
    if (_confirmed) return l10n.loginSuccess;
    return _hint.isEmpty ? l10n.loginBilibiliScanHint : _hint;
  }

  /// 状态机 → 二维码区展示状态。
  QrLoginPhase get _phase {
    if (_loading) return QrLoginPhase.loading;
    if (_error.isNotEmpty && _url.isEmpty) return QrLoginPhase.error;
    if (_url.isEmpty) return QrLoginPhase.blank;
    if (_confirmed) return QrLoginPhase.confirmed;
    if (_expired) return QrLoginPhase.expired;
    return QrLoginPhase.waiting;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return QrLoginScaffold(
      onDismiss: () => Navigator.of(context).pop(),
      child: QrLoginCard(
        title: l10n.loginQrLogin,
        metrics: qrLoginCardMetrics,
        phase: _phase,
        qr: QrImageView(data: _url, size: 260, padding: 8),
        errorMessage: _error,
        onRefresh: _createQr,
        refreshLabel: l10n.loginRefreshQr,
        retryLabel: l10n.commonRetry,
        statusText: _statusText(l10n),
        statusIsError: _expired,
        showRefresh: !_loading && !_confirmed && !_expired && _url.isNotEmpty,
      ),
    );
  }
}
