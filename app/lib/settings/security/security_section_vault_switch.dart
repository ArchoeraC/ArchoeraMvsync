// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// ignore_for_file: invalid_use_of_protected_member

part of '../security_section.dart';

extension _SecuritySectionVaultSwitchActions on _SecuritySectionState {
  /// 切换 Argon2id 强度预设：验证当前口令 → `set-kdf` 重封装口令槽
  /// （主密钥与条目不变）→ 持久化预设。失败显示 vault 返回的错误。
  Future<void> _onKdfPresetChanged(String preset) async {
    if (_deviceBusy || preset == ref.read(appPrefsProvider).vaultKdfPreset) {
      return;
    }
    final l10n = context.l10n;
    final pw = await _promptRecoveryPassword(
      title: l10n.settingsKdfPasswordTitle,
      description: l10n.settingsKdfPasswordDesc,
      hint: l10n.settingsKdfPasswordHint,
    );
    if (pw == null || pw.isEmpty || !mounted) return;
    setState(() => _deviceBusy = true);
    try {
      final s = getRuntime().sessionStore;
      if (s is VaultSessionStore) {
        await s.setKdfPreset(preset, password: pw);
      } else {
        await StreamingStore.setKdfPreset(preset, password: pw);
      }
      ref.read(appPrefsProvider.notifier).setVaultKdfPreset(preset);
      if (!mounted) return;
      toast(l10n.toastKdfRepacked, type: ToastType.success);
    } on VaultException catch (e) {
      if (!mounted) return;
      toast(vaultErrorText(l10n, e), type: ToastType.error);
    } finally {
      if (mounted) setState(() => _deviceBusy = false);
      await _refreshVault();
    }
  }

  /// 切换凭据加密方案：确认（销毁重建，无迁移）→（m1/m2a）设置口令 →
  /// 销毁现有保险库 + 备份 + device.key → 按新方案初始化 →（m2a）一次性展示
  /// 恢复码 → 冷切重启。方案间加密结构不兼容，旧凭据随销毁清空需重新登录。
  Future<void> _switchScheme(String target) async {
    final l10n = context.l10n;
    final ok = await SDialog.show<bool>(
      context,
      title: l10n.settingsSchemeSwitchTitle,
      description: [
        if (target == 'file') l10n.settingsSchemeSwitchToFileWarning,
        if (target == 'plain') l10n.settingsSchemeSwitchToPlainWarning,
        l10n.settingsSchemeSwitchRebuildDesc,
        l10n.settingsSchemeSwitchEraseWarning,
      ].join('\n\n'),
      child: const SizedBox.shrink(),
      actions: [
        SButton(
          label: l10n.settingsSchemeSwitchKeep,
          variant: SButtonVariant.secondary,
          size: SButtonSize.small,
          onPressed: () => Navigator.of(context).pop(false),
        ),
        SButton(
          label: l10n.settingsSchemeSwitchConfirm,
          icon: EtaIcons.warningOutline,
          variant: SButtonVariant.primary,
          size: SButtonSize.small,
          onPressed: () => Navigator.of(context).pop(true),
        ),
      ],
    );
    if (ok != true || !mounted) return;

    // LEGACY 预检：本机系统钥匙串不可用时**先拒绝**（Linux 无 Secret Service 时
    // init-crypto 直接不支持）。绝不先 destroy：destroy 会删掉系统钥匙串里的份额，
    // 那是进程外状态、删了无法回滚（旧方案也回不去）。
    if (target == 'crypto' && !await VaultProcess.canInitCrypto()) {
      if (!mounted) return;
      await _showLegacyUnsupported();
      return;
    }

    // m1/m2a：初始化前先取解锁口令（用户取消则中止，此时尚未销毁现有数据）。
    String? password;
    if (target == 'm1' || target == 'm2a') {
      password = await _promptNewPassword();
      if (password == null || password.isEmpty || !mounted) return;
    }

    setState(() => _deviceBusy = true);
    VaultInitM2a? m2a;
    // 快照现有容器（同卷位移，保留 0600）：init 失败即回滚，避免「旧容器已删、新方案没成」
    // 把库留在「未初始化」（登录态 / MCP 密钥只留内存）。
    VaultSwitchSnapshot? snapshot;
    try {
      snapshot = VaultSwitchSnapshot.capture(resolveDataDir());
      final s = getRuntime().sessionStore;
      if (s is VaultSessionStore) await s.flush();
      await StreamingStore.flush();
      // 全量销毁：vault 文件 + 授权侧份额 + `.bak` + device.key + 本地锚点/标记。
      await VaultProcess.destroy(resolveDataDir());
      // m1/m2a 初始化按当前 Argon2id 预设选取参数（非密文，走 argv）。
      final kdf = vaultKdfPresetById(ref.read(appPrefsProvider).vaultKdfPreset);
      switch (target) {
        case 'file':
          await VaultProcess.initFile(resolveDataDir());
        case 'plain':
          await VaultProcess.initPlain(resolveDataDir());
        case 'm1':
          await VaultProcess.initM1(
            resolveDataDir(),
            password!,
            kdfM: kdf.mKiB,
            kdfT: kdf.t,
            kdfP: kdf.p,
          );
        case 'm2a':
          m2a = await VaultProcess.initM2a(
            resolveDataDir(),
            password!,
            kdfM: kdf.mKiB,
            kdfT: kdf.t,
            kdfP: kdf.p,
          );
        case 'm2b':
          await VaultProcess.initM2b(resolveDataDir());
        case 'crypto':
        default:
          await VaultProcess.initCrypto(resolveDataDir());
      }
      // 初始化后**自验证**（安全网）：用刚输入的口令真实解锁一次。
      // 失败 → 抛异常 → catch 里 restore() 回滚快照（旧库原封不动）——
      // 杜绝「新库自己的口令打不开 + 旧库已销毁」的丢库事故（2026-10-14 实录）。
      await VaultProcess.verifyUnlock(
        resolveDataDir(),
        password: (target == 'm1' || target == 'm2a') ? password : null,
      );
      // 先持久化方案，再作废旧容器：中断也不会出现「容器是新的、pref 是旧的」。
      ref.read(appPrefsProvider.notifier).setCredentialScheme(target);
      if (target == 'm2a') {
        // m2a 恢复码随新库重新生成：作废旧确认标记 → 强制重新备份。
        ref.read(appPrefsProvider.notifier).setM2aRecoveryAcked(false);
      }
      snapshot.discard(); // 验证通过：旧容器作废（各方案密文结构不兼容）
      if (target == 'm2a' && m2a != null && m2a.recoveryCode.isNotEmpty) {
        if (!mounted) return;
        await _showRecoveryCode(m2a.recoveryCode);
      }
      if (!mounted) return;
      if (await _promptRestartAfterModeChange() && mounted) {
        await _restartApp();
        return;
      }
      toast(l10n.toastSchemeSwitched, type: ToastType.success);
    } on VaultException catch (e) {
      snapshot?.restore(); // 回滚到切换前（旧方案继续可用）
      toast(
        '${vaultErrorText(l10n, e)}\n${l10n.toastSchemeSwitchFailedKept}',
        type: ToastType.error,
      );
    } catch (e) {
      snapshot?.restore();
      Log.w('vault', 'switch credential scheme failed: $e');
      toast(
        '${l10n.vaultErrGeneric}\n${l10n.toastSchemeSwitchFailedKept}',
        type: ToastType.error,
      );
    } finally {
      if (mounted) setState(() => _deviceBusy = false);
      await _refreshVault();
    }
  }

  /// 新口令输入（含二次确认）；不一致/为空时确认按钮禁用。返回 null = 取消。
  Future<String?> _promptNewPassword() {
    final l10n = context.l10n;
    return SDialog.show<String>(
      context,
      title: l10n.settingsSchemePasswordTitle,
      description: l10n.settingsSchemePasswordDesc,
      child: _NewPasswordField(
        hint: l10n.settingsSchemePasswordHint,
        confirmHint: l10n.settingsSchemePasswordConfirmHint,
        mismatch: l10n.settingsSchemePasswordMismatch,
        cancelLabel: l10n.commonCancel,
        confirmLabel: l10n.commonConfirm,
      ),
    );
  }

  Future<bool> _promptRestartAfterModeChange() async {
    final l10n = context.l10n;
    final res = await SDialog.show<bool>(
      context,
      title: l10n.settingsVaultRestartTitle,
      description: l10n.settingsVaultRestartDesc,
      child: const SizedBox.shrink(),
      actions: [
        SButton(
          label: l10n.settingsVaultRestartLater,
          variant: SButtonVariant.secondary,
          size: SButtonSize.small,
          onPressed: () => Navigator.of(context).pop(false),
        ),
        SButton(
          label: l10n.settingsVaultRestartNow,
          icon: EtaIcons.refreshAnticlockwise,
          variant: SButtonVariant.primary,
          size: SButtonSize.small,
          onPressed: () => Navigator.of(context).pop(true),
        ),
      ],
    );
    return res == true;
  }

  Future<void> _restartApp() async {
    try {
      await Process.start(
        Platform.resolvedExecutable,
        Platform.executableArguments,
        mode: ProcessStartMode.detached,
      );
    } catch (e) {
      Log.e('vault', 'restart app failed (please restart manually): $e');
    }
    await quitApplication(ref);
  }

  /// 本机系统钥匙串不可用 → LEGACY 无法启用：给出**明确原因与替代方案**（不销毁任何东西）。
  Future<void> _showLegacyUnsupported() async {
    final l10n = context.l10n;
    await SDialog.show<void>(
      context,
      title: l10n.settingsSchemeCryptoTitle,
      description: l10n.settingsSchemeUnsupportedLegacy,
      child: const SizedBox.shrink(),
      actions: [
        SButton(
          label: l10n.commonConfirm,
          variant: SButtonVariant.primary,
          size: SButtonSize.small,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }
}
