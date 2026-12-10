// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 扫码登录页的共享 tab 组件（扫码 / 手机号 / 邮箱）。
///
/// 网易与酷狗登录页的 tab 栏、切换动画、手机号 / 邮箱表单完全同构，
/// 差异只在提交动作背后的 API。本文件只做展示，业务回调由各平台传入。
library;

import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../common/anim.dart';

import 'package:archoera_mvsync/eta/icon/eta_icons.dart';

/// 登录方式 tab 栏（扫码 / 手机号 / 邮箱）。
class QrLoginTabBar extends StatelessWidget {
  const QrLoginTabBar({
    super.key,
    required this.selected,
    required this.onSelected,
  });

  /// 当前高亮的 tab 下标。
  final int selected;

  /// 点击 tab 的回调。
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = context.l10n;
    final tabs = [l10n.loginTabQr, l10n.loginTabPhone, l10n.loginTabEmail];
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = 0; i < tabs.length; i++)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: TextButton(
              onPressed: () => onSelected(i),
              style: TextButton.styleFrom(
                foregroundColor: selected == i
                    ? scheme.primary
                    : scheme.onSurfaceVariant,
                textStyle: TextStyle(
                  fontWeight: selected == i ? FontWeight.w600 : FontWeight.w400,
                ),
                minimumSize: const Size(0, 36),
                padding: const EdgeInsets.symmetric(horizontal: 12),
              ),
              child: Text(tabs[i]),
            ),
          ),
      ],
    );
  }
}

/// tab 内容切换动画：旧内容先整体淡出，再换内容并平滑动画卡片高度。
class QrLoginTabTransition extends StatelessWidget {
  const QrLoginTabTransition({
    super.key,
    required this.switching,
    required this.child,
  });

  /// 是否处于旧内容淡出阶段（透明度 0）。
  final bool switching;

  /// 当前渲染的 tab 内容。
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedSize(
      duration: animDuration(context, const Duration(milliseconds: 250)),
      curve: Curves.easeInOutCubic,
      alignment: Alignment.topCenter,
      child: AnimatedOpacity(
        opacity: switching ? 0 : 1,
        duration: animDuration(context, const Duration(milliseconds: 180)),
        curve: Curves.easeInOut,
        child: child,
      ),
    );
  }
}

/// 手机号验证码登录表单。
class QrLoginPhoneTab extends StatelessWidget {
  const QrLoginPhoneTab({
    super.key,
    required this.phoneController,
    required this.codeController,
    required this.busy,
    required this.countdown,
    required this.error,
    required this.onSendCode,
    required this.onSubmit,
  });

  final TextEditingController phoneController;
  final TextEditingController codeController;

  /// 提交中 / 发码中（禁用输入与按钮）。
  final bool busy;

  /// 验证码重发倒计时（秒，0 表示可发送）。
  final int countdown;

  /// 表单错误文案（空表示无错误）。
  final String error;

  /// 发送验证码。
  final VoidCallback onSendCode;

  /// 提交登录。
  final VoidCallback onSubmit;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = context.l10n;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: phoneController,
          keyboardType: TextInputType.phone,
          enabled: !busy,
          decoration: InputDecoration(
            isDense: true,
            prefixIcon: const Icon(EtaIcons.userOutline, size: 18),
            hintText: l10n.loginPhoneHint,
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                controller: codeController,
                keyboardType: TextInputType.number,
                enabled: !busy,
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(EtaIcons.lockOutline, size: 18),
                  hintText: l10n.loginCodeHint,
                  border: const OutlineInputBorder(),
                ),
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              height: 48,
              child: FilledButton.tonal(
                onPressed: (busy || countdown > 0) ? null : onSendCode,
                child: Text(
                  countdown > 0 ? '${countdown}s' : l10n.loginSendCode,
                ),
              ),
            ),
          ],
        ),
        if (error.isNotEmpty) _errorText(error, scheme),
        const SizedBox(height: 16),
        SizedBox(
          width: double.infinity,
          child: FilledButton(
            onPressed: busy ? null : onSubmit,
            child: busy ? _spinner() : Text(l10n.loginSubmit),
          ),
        ),
      ],
    );
  }
}

/// 邮箱密码登录表单。
class QrLoginEmailTab extends StatelessWidget {
  const QrLoginEmailTab({
    super.key,
    required this.emailController,
    required this.passwordController,
    required this.emailIcon,
    required this.busy,
    required this.error,
    required this.onSubmit,
  });

  final TextEditingController emailController;
  final TextEditingController passwordController;

  /// 邮箱输入框前缀图标。
  final IconData emailIcon;

  /// 提交中（禁用输入与按钮）。
  final bool busy;

  /// 表单错误文案（空表示无错误）。
  final String error;

  /// 提交登录。
  final VoidCallback onSubmit;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = context.l10n;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: emailController,
          keyboardType: TextInputType.emailAddress,
          enabled: !busy,
          decoration: InputDecoration(
            isDense: true,
            prefixIcon: Icon(emailIcon, size: 18),
            hintText: l10n.loginEmailHint,
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: passwordController,
          obscureText: true,
          enabled: !busy,
          onSubmitted: (_) => onSubmit(),
          decoration: InputDecoration(
            isDense: true,
            prefixIcon: const Icon(EtaIcons.lockOutline, size: 18),
            hintText: l10n.loginPasswordHint,
            border: const OutlineInputBorder(),
          ),
        ),
        if (error.isNotEmpty) _errorText(error, scheme),
        const SizedBox(height: 10),
        // 说明：平台可能在邮箱登录时下发短信验证（服务端安全策略）
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              EtaIcons.informationOutline,
              size: 14,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                l10n.loginEmailRiskHint,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        SizedBox(
          width: double.infinity,
          child: FilledButton(
            onPressed: busy ? null : onSubmit,
            child: busy ? _spinner() : Text(l10n.loginSubmit),
          ),
        ),
      ],
    );
  }
}

Widget _errorText(String message, ColorScheme scheme) {
  return Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Row(
      children: [
        Icon(EtaIcons.alertOutline, size: 14, color: scheme.error),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            message,
            style: TextStyle(fontSize: 12, color: scheme.error),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    ),
  );
}

Widget _spinner() => const SizedBox(
  width: 18,
  height: 18,
  child: CircularProgressIndicator(strokeWidth: 2.2),
);
