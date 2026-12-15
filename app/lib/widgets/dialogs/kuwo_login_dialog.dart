// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// KW 扫码登录对话框。
///
/// KW 的二维码由服务端现画（`qrlogin/qrcode/pc/{token}` 直接返回 PNG 字节），
/// 客户端只需展示 + 轮询 `check` / `checkScan` / `checkCancel` 三条查询。
/// 状态为 [KwQrState.confirmed] 时门面已把 uid/sid 落盘并通知注册表。
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/kuwo/kuwo_api.dart';
import '../../stores/providers.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../l10n/l10n.dart';
import '../common/toast.dart';
import 'login_risk_notice.dart';
import 'qr_login/qr_login.dart';

part 'kuwo_login_dialog/kuwo_login_dialog_view.dart';

/// 打开 KW 扫码登录弹窗（先弹登录风险提示，确认后才继续）。
/// 返回 true 表示登录成功。
Future<bool> showKuwoLoginDialog(BuildContext context) async {
  if (!await showLoginRiskNotice(context)) return false;
  if (!context.mounted) return false;
  final ok = await showDialog<bool>(
    context: context,
    barrierColor: Colors.transparent,
    barrierDismissible: true,
    builder: (_) => const _KuwoLoginDialog(),
  );
  return ok == true;
}

class _KuwoLoginDialog extends ConsumerStatefulWidget {
  const _KuwoLoginDialog();

  @override
  ConsumerState<_KuwoLoginDialog> createState() => _KuwoLoginDialogState();
}

class _KuwoLoginDialogState extends ConsumerState<_KuwoLoginDialog> {
  Timer? _poll;
  List<int>? _qrBytes;
  String _token = '';
  bool _loading = true;
  bool _polling = false;
  bool _expired = false;
  bool _confirmed = false;
  String _error = '';
  String _hint = '';

  KuwoApi get _api => ref.read(kuwoApiProvider);

  @override
  void initState() {
    super.initState();
    unawaited(_createQr());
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
      _token = '';
      _qrBytes = null;
    });
    _poll?.cancel();
    try {
      final session = await _api.qrStart();
      if (!mounted) return;
      setState(() {
        _token = session.token;
        _qrBytes = session.qrImage;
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
    if (_token.isEmpty || _confirmed || _expired || _polling) return;
    _polling = true;
    try {
      final poll = await _api.qrPoll(_token);
      if (!mounted) return;
      switch (poll.state) {
        case KwQrState.confirmed:
          _poll?.cancel();
          setState(() => _confirmed = true);
          if (!mounted) return;
          Navigator.of(context).pop(true);
          toast(context.l10n.loginSuccess);
        case KwQrState.expired:
          _poll?.cancel();
          setState(() {
            _expired = true;
            _error = context.l10n.loginQrExpiredRegenerate;
          });
        case KwQrState.scanned:
          setState(() => _hint = context.l10n.loginWaitingConfirm);
        case KwQrState.waiting:
          break;
      }
    } catch (e) {
      // 轮询失败不打断扫码：下一拍继续（网络抖动 / 节点切换都常见）。
      if (mounted) setState(() => _hint = '${context.l10n.loginFailed}: $e');
    } finally {
      _polling = false;
    }
  }

  String _statusText(AppLocalizations l10n) {
    if (_loading) return l10n.loginFetchingQr;
    if (_expired) return l10n.loginQrExpired;
    if (_confirmed) return l10n.loginSuccess;
    return _hint;
  }

  @override
  Widget build(BuildContext context) => _buildKuwoLoginDialog(context);
}
