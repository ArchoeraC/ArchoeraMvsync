// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 播放页全局遮罩预设（顶/底渐隐强度）。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../stores/app_prefs.dart';

class PlayerScrimOverlay extends ConsumerWidget {
  const PlayerScrimOverlay({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final preset = ref.watch(
      appPrefsProvider.select((p) => p.playerScrimPreset),
    );
    if (preset == 'none') return const SizedBox.shrink();
    final (top, bottom) = switch (preset) {
      'subtle' => (0.10, 0.16),
      'strong' => (0.34, 0.50),
      _ => (0.18, 0.30),
    };
    return IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            stops: const [0.0, 0.28, 0.72, 1.0],
            colors: [
              Colors.black.withValues(alpha: top),
              Colors.black.withValues(alpha: 0.0),
              Colors.black.withValues(alpha: 0.0),
              Colors.black.withValues(alpha: bottom),
            ],
          ),
        ),
      ),
    );
  }
}
