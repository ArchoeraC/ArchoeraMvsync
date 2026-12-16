// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:material_ui/material_ui.dart';

/// 首页动作卡片（图标 + 标题 + 副标题）。
class HomeActionCard extends StatelessWidget {
  const HomeActionCard({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.dense = false,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  /// 手机竖屏紧凑形态：缩小内边距/图标，给双列卡片留出更多文字宽度。
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final iconBox = dense ? 38.0 : 42.0;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: Material(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(dense ? 11 : 12),
        child: InkWell(
          borderRadius: BorderRadius.circular(dense ? 11 : 12),
          hoverColor: scheme.onSurface.withValues(alpha: 0.04),
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.all(dense ? 12 : 14),
            child: Row(
              children: [
                Container(
                  width: iconBox,
                  height: iconBox,
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(dense ? 10 : 11),
                  ),
                  child: Icon(
                    icon,
                    size: dense ? 19 : 21,
                    color: scheme.primary,
                  ),
                ),
                SizedBox(width: dense ? 10 : 12),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: dense ? 13.5 : 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: dense ? 11 : 11.5,
                          color: scheme.onSurfaceVariant.withValues(
                            alpha: 0.75,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
