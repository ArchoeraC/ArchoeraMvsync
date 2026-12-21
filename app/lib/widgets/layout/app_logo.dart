// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:material_ui/material_ui.dart';
import 'package:archoera_mvsync/eta/mark/eta_mark.dart';

/// Solo 音符，颜色跟随当前主题主色（与侧边栏字标一致），留白与根目录
/// logo.svg 一致。
class AppLogo extends StatelessWidget {
  const AppLogo({super.key, this.size = 30});

  /// Logo 边长（含留白）；默认 30（侧边栏尺寸）。
  final double size;

  @override
  Widget build(BuildContext context) {
    return Icon(
      EtaMark.brand,
      size: size,
      color: Theme.of(context).colorScheme.primary,
    );
  }
}
