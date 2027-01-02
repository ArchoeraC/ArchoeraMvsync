// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../security_section.dart';

class _SecurityBanner extends StatelessWidget {
  const _SecurityBanner({
    required this.padding,
    required this.icon,
    required this.text,
    required this.scheme,
    required this.button,
    this.tone,
  });

  final EdgeInsets padding;
  final IconData icon;
  final String text;
  final ColorScheme scheme;
  final Widget button;

  /// 强调色（默认危险红；恢复码提醒等警示场景可传 scheme.tertiary）。
  final Color? tone;

  @override
  Widget build(BuildContext context) {
    final color = tone ?? scheme.error;
    return Padding(
      padding: padding,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Row(
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                text,
                style: TextStyle(fontSize: 12, color: color, height: 1.35),
              ),
            ),
            const SizedBox(width: 8),
            button,
          ],
        ),
      ),
    );
  }
}

class _SchemeCard extends StatelessWidget {
  const _SchemeCard({
    required this.value,
    required this.selected,
    this.selectedOverride,
    required this.busy,
    required this.title,
    required this.badge,
    required this.badgeColor,
    required this.desc,
    required this.icon,
    required this.onTap,
  });

  final String value;
  final String selected;

  /// 覆盖选中态（用于「一组多档」的合并卡：组内任一档都算选中）；null = 按 [value] 比对。
  final bool? selectedOverride;
  final bool busy;
  final String title;
  final String badge;
  final Color badgeColor;
  final String desc;
  final IconData icon;
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isSelected = selectedOverride ?? (value == selected);
    final fg = isSelected ? badgeColor : scheme.onSurface;
    return SStateLayer(
      enabled: !busy,
      onTap: busy ? null : () => onTap(value),
      borderRadius: BorderRadius.circular(12),
      selected: isSelected,
      semanticsButton: false,
      excludeFromSemantics: true,
      child: AnimatedContainer(
          duration: animDuration(context, const Duration(milliseconds: 150)),
          curve: Curves.easeOut,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: isSelected
                ? badgeColor.withValues(alpha: 0.08)
                : scheme.onSurface.withValues(alpha: 0.04),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isSelected
                  ? badgeColor.withValues(alpha: 0.8)
                  : scheme.outlineVariant.withValues(alpha: 0.5),
              width: isSelected ? 1.6 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, size: 18, color: fg),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: fg,
                      ),
                    ),
                  ),
                  if (isSelected)
                    Icon(EtaIcons.checkCircle, size: 16, color: badgeColor),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                desc,
                style: TextStyle(
                  fontSize: 10.5,
                  height: 1.35,
                  color: busy
                      ? scheme.onSurfaceVariant.withValues(alpha: 0.35)
                      : scheme.onSurfaceVariant.withValues(alpha: 0.8),
                ),
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  badge,
                  style: TextStyle(
                    fontSize: 9.5,
                    color: badgeColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
  }
}
