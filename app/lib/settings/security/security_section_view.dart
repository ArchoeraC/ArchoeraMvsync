// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../security_section.dart';

extension _SecuritySectionView on _SecuritySectionState {
  Widget _buildSecuritySection(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final hasAny = _hasStreaming || _hasSession || _hasUserDb;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingSection(
          title: l10n.settingsSecuritySection,
          note: l10n.settingsSecurityNote,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
              child: Row(
                children: [
                  SButton(
                    label: l10n.settingsCacheRefresh,
                    icon: EtaIcons.refresh,
                    variant: SButtonVariant.ghost,
                    size: SButtonSize.small,
                    onPressed: _refresh,
                  ),
                  const Spacer(),
                  SButton(
                    label: l10n.settingsSecurityDestroyAll,
                    icon: EtaIcons.deleteOutline,
                    variant: SButtonVariant.error,
                    size: SButtonSize.small,
                    onPressed: hasAny ? _destroyAll : null,
                  ),
                ],
              ),
            ),
            _buildDestroyRow(
              context,
              icon: EtaIcons.serverOutline,
              title: l10n.settingsSecurityStreaming,
              info:
                  '${streamingServersPath()}\n${_formatBytes(_streamingBytes)} · ${l10n.settingsSecurityStreamingCount(count: _streamingCount)} · ${l10n.settingsSecurityStreamingDesc}',
              enabled: _hasStreaming,
              onDestroy: _destroyStreaming,
            ),
            _buildDestroyRow(
              context,
              icon: EtaIcons.userOutline,
              title: l10n.settingsSecuritySession,
              info:
                  '${vaultFilePath()}\n${_formatBytes(_sessionBytes)} · ${l10n.settingsSecuritySessionDesc}'
                  '${_neteaseOnline || _kugouOnline ? ' · ${l10n.settingsSecurityLoggedIn}' : ''}',
              enabled: _hasSession,
              onDestroy: _destroySession,
            ),
            _buildDestroyRow(
              context,
              icon: EtaIcons.storageOutline,
              title: l10n.settingsSecurityUserDb,
              info:
                  '${userDbPath()}\n${_formatBytes(_userDbBytes)} · ${l10n.settingsSecurityUserDbDesc}',
              enabled: _hasUserDb,
              onDestroy: _destroyUserDb,
            ),
          ],
        ),
        _buildDeviceBindSection(l10n, scheme),
      ],
    );
  }

  Widget _buildDestroyRow(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String info,
    required bool enabled,
    required VoidCallback onDestroy,
  }) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    return SettingTile(
      icon: icon,
      title: title,
      subtitle: info,
      trailing: IconButton(
        tooltip: l10n.settingsSecurityDestroy,
        iconSize: 18,
        visualDensity: VisualDensity.compact,
        onPressed: enabled ? onDestroy : null,
        icon: Icon(
          EtaIcons.wastebasketOutline,
          color: enabled
              ? scheme.error
              : scheme.onSurface.withValues(alpha: 0.25),
        ),
      ),
    );
  }

  Widget _buildDeviceBindSection(AppLocalizations l10n, ColorScheme scheme) {
    return SettingSection(
      title: l10n.settingsSchemeSection,
      note: l10n.settingsSchemeNote,
      children: [
        if (_scheme == 'plain')
          _SecurityBanner(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
            icon: EtaIcons.alertOutline,
            text: l10n.settingsSchemePlainDesc,
            scheme: scheme,
            button: const SizedBox.shrink(),
          ),
        // 恢复码解锁入口：设备因子缺失（needsRecovery）**或**本会话未解锁
        // （needsUnlock，例如口令记不得）时都要可用 —— 否则只给了口令一条路，
        // 用户会被卡住（2026-10-14 反馈：设置里解锁用不了恢复码）。
        if (_needsRecovery || _needsUnlock)
          _SecurityBanner(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
            icon: EtaIcons.keyOutline,
            text: _needsRecovery
                ? l10n.settingsDeviceBindRecoveryBanner
                : l10n.vaultUnlockRecoveryDesc,
            scheme: scheme,
            button: SButton(
              label: _needsRecovery
                  ? l10n.settingsDeviceBindRecover
                  : l10n.vaultUnlockRecoveryTitle,
              variant: SButtonVariant.secondary,
              size: SButtonSize.small,
              onPressed: _deviceBusy ? null : _recoverVault,
            ),
          ),
        if (_needsUnlock && !_needsRecovery)
          _SecurityBanner(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
            icon: EtaIcons.lockOutline,
            text: l10n.vaultUnlockDesc,
            scheme: scheme,
            button: SButton(
              label: l10n.vaultUnlockTitle,
              variant: SButtonVariant.secondary,
              size: SButtonSize.small,
              onPressed: _deviceBusy ? null : _unlockWithPassword,
            ),
          ),
        if (_shareBroken)
          _SecurityBanner(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
            icon: EtaIcons.pic2Outline,
            text: l10n.settingsVaultShareBrokenBanner,
            scheme: scheme,
            button: SButton(
              label: l10n.settingsVaultShareBrokenRebuild,
              variant: SButtonVariant.secondary,
              size: SButtonSize.small,
              onPressed: _deviceBusy ? null : _destroyBrokenVault,
            ),
          ),
        if (_m2aRecoveryReminder)
          _SecurityBanner(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
            icon: EtaIcons.warningOutline,
            text: l10n.settingsSchemeRecoveryReminder,
            scheme: scheme,
            tone: scheme.tertiary,
            button: SButton(
              label: l10n.settingsSchemeRecoveryReminderAck,
              variant: SButtonVariant.secondary,
              size: SButtonSize.small,
              onPressed: _deviceBusy ? null : _ackRecoveryCode,
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
          child: _buildSchemeGrid(l10n, scheme),
        ),
        if (isVaultScheme(_scheme)) _buildVaultVariantSlider(l10n, scheme),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
          child: Row(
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
                  _schemeDescFor(
                    l10n,
                    vaultSchemeAtSliderIndex(
                      _vaultSliderPending ?? vaultSchemeSliderIndex(_scheme),
                    ),
                  ),
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.4,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
                  ),
                ),
              ),
            ],
          ),
        ),
        _buildKdfSelector(l10n, scheme),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 2, 14, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                EtaIcons.wastebasketOutline,
                size: 14,
                color: scheme.error.withValues(alpha: 0.8),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  l10n.settingsSchemeResetHint,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.4,
                    color: scheme.error.withValues(alpha: 0.8),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
