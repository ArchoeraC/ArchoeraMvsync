// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// ignore_for_file: invalid_use_of_protected_member

part of '../security_section.dart';

extension _SecuritySectionRecoveryActions on _SecuritySectionState {
  Future<String?> _promptRecoveryPassword({
    required String title,
    required String description,
    String? hint,
    bool optional = false,
  }) {
    final l10n = context.l10n;
    return SDialog.show<String>(
      context,
      title: title,
      description: description,
      child: _RecoveryPasswordField(
        hint: hint ?? l10n.settingsDeviceBindRecoveryHint,
        optional: optional,
        skipLabel: l10n.settingsDeviceBindSkip,
        confirmLabel: l10n.commonConfirm,
      ),
    );
  }

  /// m2a 恢复码一次性展示（不可关闭/不可返回键 dismiss，唯一按钮 = 已抄写确认）。
  /// 确认后持久化 ack 标记并移除设置页的持久备份提醒。
  ///
  /// 注：刻意**不提供**「重新生成恢复码」动作——vault 侧无 regenerate 命令，
  /// 恢复槽只在 `init-m2a` 时一次性封装；伪造一个半可用动作（失败/无效果）
  /// 不如不提供。恢复码遗失仅能销毁重建（重新初始化 m2a 会生成新恢复码）。
  Future<void> _showRecoveryCode(String code) async {
    final l10n = context.l10n;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      useRootNavigator: false,
      builder: (ctx) => PopScope(
        canPop: false,
        child: AlertDialog(
          icon: const Icon(EtaIcons.shieldOutline),
          title: Text(l10n.settingsSchemeRecoveryDialogTitle),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l10n.settingsSchemeRecoveryDialogDesc,
                style: const TextStyle(height: 1.45),
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Theme.of(ctx).colorScheme.onSurface
                      .withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: SelectableText(
                  code,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 1.1,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: SButton(
                  label: l10n.settingsSchemeRecoveryCopy,
                  variant: SButtonVariant.ghost,
                  size: SButtonSize.small,
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: code));
                    if (!ctx.mounted) return;
                    toast(
                      l10n.settingsSchemeRecoveryCopied,
                      type: ToastType.success,
                    );
                  },
                ),
              ),
            ],
          ),
          actions: [
            FilledButton(
              onPressed: () {
                ref.read(appPrefsProvider.notifier).setM2aRecoveryAcked(true);
                Navigator.of(ctx).pop();
              },
              child: Text(l10n.settingsSchemeRecoveryDialogAck),
            ),
          ],
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  /// 设置页持久提醒的「我已保存」动作（用户在别处已抄写恢复码时消费提醒）。
  void _ackRecoveryCode() {
    ref.read(appPrefsProvider.notifier).setM2aRecoveryAcked(true);
    setState(() {});
  }

  Future<void> _recoverVault() async {
    final l10n = context.l10n;
    final res = await _promptRecoveryPassword(
      title: l10n.settingsDeviceBindRecoverTitle,
      description: l10n.settingsDeviceBindRecoverDesc,
    );
    if (res == null || res.isEmpty || !context.mounted) return;
    setState(() => _deviceBusy = true);
    try {
      var ok = false;
      final s = getRuntime().sessionStore;
      if (s is VaultSessionStore) ok = await s.recover(res);
      if (await StreamingStore.recover(res)) ok = true;
      if (!ok) {
        toast(l10n.toastDeviceBindRecoverFailed, type: ToastType.error);
        return;
      }
      // **必须**：解锁成功后的统一收尾（失效锁定期的空会话缓存 + 重读登录态）。
      // 此前本入口只解锁了库、漏了这步 → 「恢复码解锁后登录态读不回来」（2026-10-14 实录）。
      await refreshAfterVaultUnlock(ref);
      if (!mounted) return;
      toast(l10n.toastDeviceBindRecovered, type: ToastType.success);
    } on VaultException catch (e) {
      toast(vaultErrorText(l10n, e), type: ToastType.error);
    } finally {
      if (mounted) setState(() => _deviceBusy = false);
      await _refreshVault();
    }
  }

  /// 本会话用**口令**解锁（m1/m2a）。与解锁门同语义、同收尾：
  /// 存在此入口是为了「门被跳过 / 门关掉后」仍能补解锁——否则用户会被卡在
  /// 「内存态」（登录态读不回来）只能重启（2026-10-14 实录）。
  Future<void> _unlockWithPassword() async {
    final l10n = context.l10n;
    final pw = await _promptRecoveryPassword(
      title: l10n.vaultUnlockTitle,
      description: l10n.vaultUnlockDesc,
      hint: l10n.vaultUnlockHint,
    );
    if (pw == null || pw.isEmpty || !context.mounted) return;
    setState(() => _deviceBusy = true);
    try {
      var ok = false;
      final s = getRuntime().sessionStore;
      if (s is VaultSessionStore) ok = await s.unlockWithPassword(pw);
      if (await StreamingStore.unlockWithPassword(pw)) ok = true;
      if (!ok) {
        toast(l10n.vaultUnlockFailed, type: ToastType.error);
        return;
      }
      await refreshAfterVaultUnlock(ref);
    } on VaultException catch (e) {
      toast(vaultErrorText(l10n, e), type: ToastType.error);
    } finally {
      if (mounted) setState(() => _deviceBusy = false);
      await _refreshVault();
    }
  }
}
