// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 播放条「整条填充」进度样式（`player.barProgressStyle = fill`）。
///
/// 已播放部分按进度从左向右铺满整条播放条的底色；进度本身每 50ms 更新，
/// 由调用方放在独立重绘层（`RepaintBoundary`）里，避免带动播放条内容重绘。
///
/// 透明度处理（图片模式）：播放条本体是 `surfaceBright@0.7` + 背景模糊的
/// 毛玻璃（见 `AppTheme` 的 `playerBarBackground`）。填充必须保持半透明，
/// 否则会盖出一块不透明的实色、破坏毛玻璃；图片模式用更高的 alpha 补偿
/// 半透明底色，纯色模式用更低一档的 alpha 避免压过面板实底。填充只画在
/// `Material` 内侧（玻璃/模糊之上、内容之下），因此不会把背景图糊掉。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/playback/playback_notifier.dart';

class BarProgressFill extends ConsumerWidget {
  const BarProgressFill({super.key, this.dragMs, this.imageMode = false});

  /// 拖动中的进度（ms）；null = 跟随播放器实时位置。
  final double? dragMs;

  /// 图片背景风格（播放条为半透明毛玻璃）时为 true。
  final bool imageMode;

  /// 进度边缘高亮线宽（px）。
  static const double _edgeWidth = 1.5;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(
      playbackProvider.select((s) => (pos: s.position, dur: s.duration)),
    );
    final durMs = s.dur.inMilliseconds;
    final ms = (dragMs ?? s.pos.inMilliseconds)
        .clamp(0, durMs < 1 ? 1 : durMs)
        .toDouble();
    final fraction = durMs < 1 ? 0.0 : (ms / durMs).clamp(0.0, 1.0);
    if (fraction <= 0) return const SizedBox.shrink();

    final scheme = Theme.of(context).colorScheme;
    // 图片模式：底色本身是 0.7 半透明 + 模糊，填充取更高 alpha 才能看清；
    // 纯色模式：面板是实底，低一档 alpha 更克制、不抢文字对比度。
    final fill = scheme.primary.withValues(alpha: imageMode ? 0.22 : 0.14);
    final edge = scheme.primary.withValues(alpha: imageMode ? 0.55 : 0.42);

    return IgnorePointer(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final filled = constraints.maxWidth * fraction;
          final maxLeft = (constraints.maxWidth - _edgeWidth).clamp(
            0.0,
            double.infinity,
          );
          return Stack(
            fit: StackFit.expand,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: SizedBox(
                  width: filled,
                  height: constraints.maxHeight,
                  child: ColoredBox(color: fill),
                ),
              ),
              Positioned(
                left: (filled - _edgeWidth).clamp(0.0, maxLeft),
                top: 0,
                bottom: 0,
                width: _edgeWidth,
                child: ColoredBox(color: edge),
              ),
            ],
          );
        },
      ),
    );
  }
}
