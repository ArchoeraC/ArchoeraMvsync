// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../settings_sections.dart';

/// archoera:// 协议注册开关（系统集成）。
class _ProtocolRegisterTile extends ConsumerWidget {
  const _ProtocolRegisterTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final prefs = ref.watch(appPrefsProvider);
    final caps = ref.read(platformCapabilitiesProvider);
    final available = caps.deepLinkAvailable;
    return SettingSwitchTile(
      icon: EtaIcons.link,
      title: l10n.settingsRegisterProtocol,
      subtitle: !available
          ? l10n.settingsRegisterProtocolUnavailable
          : (prefs.registerProtocol
                ? l10n.settingsRegisterProtocolOn
                : l10n.settingsRegisterProtocolOff),
      value: prefs.registerProtocol && available,
      enabled: available,
      onChanged: available
          ? (v) async {
              final notifier = ref.read(appPrefsProvider.notifier);
              if (v) {
                final ok = await caps.deepLink.register('archoera');
                if (!ok) {
                  toast(
                    l10n.settingsRegisterProtocolFailed,
                    type: ToastType.error,
                  );
                  return;
                }
                notifier.setRegisterProtocol(true);
              } else {
                await caps.deepLink.unregister('archoera');
                notifier.setRegisterProtocol(false);
              }
            }
          : null,
    );
  }
}

class _EngineOptionTile extends StatelessWidget {
  const _EngineOptionTile({
    required this.icon,
    required this.title,
    required this.desc,
    required this.selected,
    required this.busy,
    required this.onTap,
    this.badges = const [],
  });

  final IconData icon;
  final String title;
  final String desc;
  final bool selected;
  final bool busy;
  final VoidCallback onTap;
  final List<({String text, Color color})> badges;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = selected ? scheme.primary : scheme.onSurface;
    final textFg = busy
        ? scheme.onSurface.withValues(alpha: 0.38)
        : scheme.onSurface;
    final subFg = busy
        ? scheme.onSurfaceVariant.withValues(alpha: 0.35)
        : scheme.onSurfaceVariant.withValues(alpha: 0.75);
    return SStateLayer(
      enabled: !busy,
      onTap: busy ? null : onTap,
      borderRadius: BorderRadius.circular(10),
      selected: selected,
      stateColor: fg,
      hoverColor: busy ? Colors.transparent : scheme.onSurface.withValues(alpha: 0.05),
      pressedColor: busy ? Colors.transparent : scheme.onSurface.withValues(alpha: 0.08),
      semanticsButton: false,
      excludeFromSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: fg.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(icon, size: 18, color: fg),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            title,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: textFg,
                            ),
                          ),
                        ),
                        for (var i = 0; i < badges.length; i++) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: badges[i].color.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              badges[i].text,
                              style: TextStyle(
                                fontSize: 9.5,
                                color: badges[i].color,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      desc,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, color: subFg),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Icon(
                selected ? EtaIcons.dotCircle : EtaIcons.circleDash,
                size: 19,
                color: selected
                    ? scheme.primary
                    : busy
                    ? scheme.outlineVariant.withValues(alpha: 0.6)
                    : scheme.outlineVariant,
              ),
            ],
          ),
        ),
      );
  }
}

class _SinkDefaultCallBanner extends StatelessWidget {
  const _SinkDefaultCallBanner({this.onUseQuality});

  final VoidCallback? onUseQuality;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = context.l10n;
    final action = onUseQuality;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: scheme.error.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: scheme.error.withValues(alpha: 0.35)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(EtaIcons.warning, size: 18, color: scheme.error),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.settingsOutputDeviceDefaultIsCall,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.5,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
              ],
            ),
            if (action != null) ...[
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerRight,
                child: SButton(
                  label: l10n.settingsOutputDeviceUseQuality,
                  icon: EtaIcons.highQualityOutline,
                  variant: SButtonVariant.primary,
                  size: SButtonSize.small,
                  onPressed: action,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SinkHfpNote extends StatelessWidget {
  const _SinkHfpNote();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(EtaIcons.warning, size: 14, color: scheme.error),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              l10n.settingsOutputDeviceHfpNote,
              style: TextStyle(
                fontSize: 11.5,
                height: 1.4,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.85),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _A2dpGuideBlock extends StatefulWidget {
  const _A2dpGuideBlock();

  @override
  State<_A2dpGuideBlock> createState() => _A2dpGuideBlockState();
}

class _A2dpGuideBlockState extends State<_A2dpGuideBlock> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SStateLayer(
          onTap: () => setState(() => _open = !_open),
          borderRadius: BorderRadius.circular(8),
          hoverColor: scheme.onSurface.withValues(alpha: 0.05),
          pressedColor: scheme.onSurface.withValues(alpha: 0.08),
          excludeFromSemantics: true,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 4),
            child: Row(
              children: [
                Icon(EtaIcons.bluetooth, size: 14, color: scheme.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    l10n.settingsOutputDeviceA2dpGuideTitle,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: scheme.primary,
                    ),
                  ),
                ),
                AnimatedRotation(
                  turns: _open ? 0.5 : 0,
                  duration: const Duration(milliseconds: 180),
                  child: Icon(
                    EtaIcons.downSmall,
                    size: 16,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (_open)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
            child: Text(
              l10n.settingsOutputDeviceA2dpGuideDesc,
              style: TextStyle(
                fontSize: 11.5,
                height: 1.5,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
              ),
            ),
          ),
      ],
    );
  }
}

/// PCM 内存保留策略选择行（radio-like；selected 高亮）。
class _MemoryPolicyTile extends StatelessWidget {
  const _MemoryPolicyTile({
    required this.label,
    required this.subtitle,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = selected ? scheme.primary : scheme.onSurfaceVariant;
    final textFg = scheme.onSurface;
    final subFg = scheme.onSurfaceVariant.withValues(alpha: 0.75);
    return SStateLayer(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      selected: selected,
      stateColor: fg,
      excludeFromSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Row(
          children: [
            Icon(
              selected ? EtaIcons.dotCircle : EtaIcons.circleDash,
              size: 19,
              color: fg,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: textFg,
                    ),
                  ),
                  if (subtitle.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        subtitle,
                        style: TextStyle(fontSize: 11.5, color: subFg),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
