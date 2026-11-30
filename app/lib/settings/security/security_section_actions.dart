// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// ignore_for_file: invalid_use_of_protected_member

part of '../security_section.dart';

extension _SecuritySectionActions on _SecuritySectionState {
  Future<void> _revokeNetease() async {
    try {
      await ref.read(neteaseApiProvider).logout();
    } catch (_) {
      try {
        nmClearNeteaseCookies();
      } catch (_) {}
    }
  }

  Future<void> _revokeAll() async {
    await _revokeNetease();
    ref.read(kugouApiProvider).clearSession();
    ref.read(bilibiliApiProvider).logout();
    ref.read(neteaseAuthProvider.notifier).clear();
    await ref.read(streamingProvider.notifier).clearAll();
    ref.read(downloadControllerProvider.notifier).syncSessions();
  }

  Future<bool?> _confirmShred(BuildContext context, String title, String desc) {
    final l10n = context.l10n;
    final word = l10n.settingsSecurityConfirmWord;
    return SDialog.show<bool>(
      context,
      title: title,
      description: desc,
      child: _WordConfirmField(
        word: word,
        hint: l10n.settingsSecurityConfirmHint(word: word),
        cancelLabel: l10n.commonCancel,
        confirmLabel: l10n.settingsSecurityDestroy,
      ),
    );
  }

  Future<void> _destroyStreaming() async {
    final l10n = context.l10n;
    final ok = await _confirmShred(
      context,
      l10n.settingsSecurityConfirmTitle(name: l10n.settingsSecurityStreaming),
      l10n.settingsSecurityConfirmDesc(word: l10n.settingsSecurityConfirmWord),
    );
    if (ok != true || !context.mounted) return;
    await ref.read(streamingProvider.notifier).clearAll();
    final r = destroySensitiveFiles([streamingServersPath()]);
    _afterDestroyed(l10n.settingsSecurityStreaming, r);
  }

  Future<void> _destroySession() async {
    final l10n = context.l10n;
    final ok = await _confirmShred(
      context,
      l10n.settingsSecurityConfirmTitle(name: l10n.settingsSecuritySession),
      l10n.settingsSecurityConfirmDesc(word: l10n.settingsSecurityConfirmWord),
    );
    if (ok != true || !context.mounted) return;
    await _revokeAll();
    try {
      await VaultProcess.destroy(resolveDataDir());
    } catch (_) {}
    // SEC-10：MCP 访问密钥随 vault 销毁（uid `mcp:accessKey`）一并失效；
    // 清内存缓存并移除历史 prefs.json 明文键。
    McpKeyStore.reset();
    McpKeyStore.clearLegacy(resolveDataDir());
    final r = destroySensitiveFiles([vaultFilePath(), sessionStorePath()]);
    _afterDestroyed(l10n.settingsSecuritySession, r);
  }

  Future<void> _destroyBrokenVault() async {
    await _destroySession();
    if (!mounted) return;
    await _restartApp();
  }

  Future<void> _destroyUserDb() async {
    final l10n = context.l10n;
    final ok = await _confirmShred(
      context,
      l10n.settingsSecurityConfirmTitle(name: l10n.settingsSecurityUserDb),
      l10n.settingsSecurityConfirmDesc(word: l10n.settingsSecurityConfirmWord),
    );
    if (ok != true || !context.mounted) return;
    final r = destroySensitiveFiles(sqliteFilePaths(userDbPath()));
    _afterDestroyed(l10n.settingsSecurityUserDb, r);
  }

  Future<void> _destroyAll() async {
    final l10n = context.l10n;
    final ok = await _confirmShred(
      context,
      l10n.settingsSecurityConfirmAllTitle,
      l10n.settingsSecurityConfirmDesc(word: l10n.settingsSecurityConfirmWord),
    );
    if (ok != true || !context.mounted) return;
    await _revokeAll();
    try {
      await VaultProcess.destroy(resolveDataDir());
    } catch (_) {}
    // SEC-10：MCP 访问密钥随 vault 销毁（uid `mcp:accessKey`）一并失效；
    // 清内存缓存并移除历史 prefs.json 明文键。
    McpKeyStore.reset();
    McpKeyStore.clearLegacy(resolveDataDir());
    final r = destroySensitiveFiles([
      streamingServersPath(),
      vaultFilePath(),
      sessionStorePath(),
      ...sqliteFilePaths(userDbPath()),
    ]);
    _afterDestroyed(null, r);
  }

  void _afterDestroyed(String? name, List<ShredResult> results) {
    _refresh();
    final failed = results
        .where((r) => r.existed && !r.shredded)
        .map((r) => r.path);
    if (!mounted) return;
    final l10n = context.l10n;
    if (failed.isNotEmpty) {
      toast(
        l10n.toastSecurityDestroyFailed(path: failed.join(', ')),
        type: ToastType.error,
      );
      return;
    }
    toast(
      name == null
          ? l10n.toastSecurityAllDestroyed
          : l10n.toastSecurityDestroyed(name: name),
      type: ToastType.success,
    );
  }
}
