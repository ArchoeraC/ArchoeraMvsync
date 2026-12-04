// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../security_section.dart';

extension _SecuritySectionSchemeView on _SecuritySectionState {
  /// Argon2id 强度选择器：仅 m1/m2a 可用（口令承载槽）；crypto/file/m2b
  /// 无口令 KDF → 置灰并给出说明。切换需验证当前口令（见 [_onKdfPresetChanged]）。
  Widget _buildKdfSelector(AppLocalizations l10n, ColorScheme scheme) {
    // 优先回显 vault 实际生效强度（status.kdf）；读取失败/未匹配回退偏好。
    final current =
        _presetIdForKdf(_vaultKdf) ??
        ref.watch(appPrefsProvider).vaultKdfPreset;
    final supports = _scheme == 'm1' || _scheme == 'm2a';
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                EtaIcons.keyOutline,
                size: 16,
                color: supports
                    ? scheme.primary
                    : scheme.onSurfaceVariant.withValues(alpha: 0.5),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  l10n.settingsKdfTitle,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: supports
                        ? scheme.onSurface
                        : scheme.onSurface.withValues(alpha: 0.5),
                  ),
                ),
              ),
              Opacity(
                opacity: supports ? 1 : 0.4,
                child: IgnorePointer(
                  ignoring: !supports || _deviceBusy,
                  child: SSegmented<String>(
                    options: [
                      SSegmentedOption('low', l10n.settingsKdfLow),
                      SSegmentedOption('medium', l10n.settingsKdfMedium),
                      SSegmentedOption('high', l10n.settingsKdfHigh),
                    ],
                    selected: current,
                    onChanged: _onKdfPresetChanged,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            supports ? l10n.settingsKdfSubtitle : l10n.settingsKdfUnsupported,
            style: TextStyle(
              fontSize: 11,
              height: 1.35,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ),
        ],
      ),
    );
  }

  /// 方案卡片响应式网格（每行两张；窄窗自动堆叠）。
  Widget _buildSchemeGrid(AppLocalizations l10n, ColorScheme scheme) {
    // Vault（M 系）三档变体合并为**一张**卡：卡名沿用 `Vault`（徽标「实验性」），
    // 具体档位在卡片下方的滑条里切换（见 [_buildVaultVariantSlider] 与
    // `vault_scheme_slider.dart`）。LEGACY / FILK 仍是各自独立的卡。
    final cards =
        <
          ({
            String value,
            String title,
            String badge,
            Color color,
            String desc,
            bool? selectedOverride,
          })
        >[
          (
            value: 'crypto',
            title: l10n.settingsSchemeCryptoTitle,
            badge: l10n.settingsSchemeCryptoBadge,
            color: scheme.primary,
            desc: l10n.settingsSchemeCryptoDesc,
            selectedOverride: null,
          ),
          (
            value: 'file',
            title: l10n.settingsSchemeFileTitle,
            badge: l10n.settingsSchemeFileBadge,
            color: scheme.tertiary,
            desc: l10n.settingsSchemeFileDesc,
            selectedOverride: null,
          ),
          (
            value: 'plain',
            title: l10n.settingsSchemePlainTitle,
            badge: l10n.settingsSchemePlainBadge,
            color: scheme.error,
            desc: l10n.settingsSchemePlainDesc,
            selectedOverride: null,
          ),
          (
            // 组卡：value 取当前变体（不在 M 系时给 M2A 作为进入默认），
            // 选中态由 isVaultScheme(_scheme) 决定（组内任一档都算选中）。
            value: isVaultScheme(_scheme) ? _scheme : 'm2a',
            title: l10n.settingsSchemeVaultTitle,
            badge: l10n.settingsSchemeVaultBadge,
            color: scheme.secondary,
            desc: l10n.settingsSchemeVaultDesc,
            selectedOverride: isVaultScheme(_scheme),
          ),
        ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final twoCol = constraints.maxWidth >= 420;
        final width = twoCol
            ? (constraints.maxWidth - 10) / 2
            : constraints.maxWidth;
        return Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (final c in cards)
              SizedBox(
                width: width,
                child: _SchemeCard(
                  value: c.value,
                  selected: _scheme,
                  selectedOverride: c.selectedOverride,
                  busy: _deviceBusy,
                  title: c.title,
                  badge: c.badge,
                  badgeColor: c.color,
                  desc: c.desc,
                  icon: EtaIcons.keyOutline,
                  onTap: _onSchemeSelected,
                ),
              ),
          ],
        );
      },
    );
  }

  /// 指定方案的「当前档位说明」。
  String _schemeDescFor(AppLocalizations l10n, String scheme) {
    switch (scheme) {
      case 'file':
        return l10n.settingsSchemeFileModeDesc;
      case 'plain':
        return l10n.settingsSchemePlainModeDesc;
      case 'm1':
        return l10n.settingsSchemeM1ModeDesc;
      case 'm2a':
        return l10n.settingsSchemeM2aModeDesc;
      case 'm2b':
        return l10n.settingsSchemeM2bModeDesc;
      case 'crypto':
      default:
        return l10n.settingsSchemeCryptoModeDesc;
    }
  }

  /// Vault 变体滑条（`M2B 仅设备` → `M1 口令` → `M2A 口令+设备`，**越往右越强**）。
  ///
  /// 拖动只更新预览（`_vaultSliderPending`），**松手**才提交给既有切换流程
  /// （[_onSchemeSelected]：确认对话框 → 重建库），避免拖拽途中反复弹窗。
  /// 档位名 / 徽标复用既有 M1/M2A/M2B 文案（无需新增本地化键）。
  Widget _buildVaultVariantSlider(AppLocalizations l10n, ColorScheme scheme) {
    final pending = _vaultSliderPending ?? vaultSchemeSliderIndex(_scheme);
    final pendingScheme = vaultSchemeAtSliderIndex(pending);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                EtaIcons.keyOutline,
                size: 14,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Text(
                _vaultVariantTitle(l10n, pendingScheme),
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                _vaultVariantBadge(l10n, pendingScheme),
                style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
          Slider(
            value: pending.toDouble(),
            min: 0,
            max: (kVaultSchemeSliderOrder.length - 1).toDouble(),
            divisions: kVaultSchemeSliderOrder.length - 1,
            label: _vaultVariantTitle(l10n, pendingScheme),
            onChanged: _deviceBusy
                ? null
                : (v) => _setVaultSliderPending(v.round()),
            onChangeEnd: _deviceBusy
                ? null
                : (v) {
                    final target = vaultSchemeAtSliderIndex(v.round());
                    _setVaultSliderPending(null);
                    _onSchemeSelected(target);
                  },
          ),
          // 三档端点标注（左弱右强）：让滑条方向一眼可读
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (final variant in kVaultSchemeSliderOrder)
                Flexible(
                  child: Text(
                    _vaultVariantBadge(l10n, variant),
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: variant == pendingScheme
                          ? scheme.primary
                          : scheme.onSurfaceVariant.withValues(alpha: 0.6),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// Vault 变体名（复用既有 M1 / M2A / M2B 文案）。
  String _vaultVariantTitle(AppLocalizations l10n, String scheme) =>
      switch (scheme) {
        'm1' => l10n.settingsSchemeM1Title,
        'm2b' => l10n.settingsSchemeM2bTitle,
        _ => l10n.settingsSchemeM2aTitle,
      };

  /// Vault 变体徽标（口令 / 双因子 / 免密）。
  String _vaultVariantBadge(AppLocalizations l10n, String scheme) =>
      switch (scheme) {
        'm1' => l10n.settingsSchemeM1Badge,
        'm2b' => l10n.settingsSchemeM2bBadge,
        _ => l10n.settingsSchemeM2aBadge,
      };

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB'];
    var v = bytes.toDouble();
    var i = 0;
    while (v >= 1024 && i < units.length - 1) {
      v /= 1024;
      i++;
    }
    return '${v.toStringAsFixed(v >= 100 ? 0 : 1)} ${units[i]}';
  }
}
