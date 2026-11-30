// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../player_page.dart';

/// 菜单里的布局缩略示意（纯几何，不加载图片）。
class _LayoutPreview extends StatelessWidget {
  const _LayoutPreview({required this.id, required this.scheme});

  final String id;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    final strong = scheme.onSurfaceVariant.withValues(alpha: 0.55);
    final weak = scheme.onSurfaceVariant.withValues(alpha: 0.30);
    Widget line(double factor) => Container(
      width: 12 * factor,
      height: 2,
      decoration: BoxDecoration(
        color: weak,
        borderRadius: BorderRadius.circular(1),
      ),
    );
    final cover = Container(
      width: 12,
      height: 12,
      decoration: BoxDecoration(
        color: strong,
        borderRadius: BorderRadius.circular(3),
      ),
    );
    final lyrics = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        line(0.75),
        const SizedBox(height: 2),
        line(1),
        const SizedBox(height: 2),
        line(0.85),
      ],
    );
    final content = switch (id) {
      'fullscreen' => Stack(
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: Container(
              width: 20,
              color: strong.withValues(alpha: 0.45),
              foregroundDecoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [Colors.transparent, strong.withValues(alpha: 0.45)],
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                ),
              ),
            ),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.only(right: 2),
              child: lyrics,
            ),
          ),
        ],
      ),
      'vutron' => Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [cover, const SizedBox(width: 4), lyrics],
          ),
          const SizedBox(height: 3),
          Container(
            width: 30,
            height: 2,
            decoration: BoxDecoration(
              color: strong.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(1),
            ),
          ),
        ],
      ),
      _ => Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [cover, const SizedBox(width: 4), lyrics],
      ),
    };
    return Container(
      width: 44,
      height: 30,
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: scheme.outline.withValues(alpha: 0.3)),
      ),
      child: content,
    );
  }
}
