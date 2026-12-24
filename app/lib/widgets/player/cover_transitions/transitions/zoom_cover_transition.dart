// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// `zoom`：旧封面放大淡出、新封面从更小处放大入场（居中无位移）。
library;

import 'package:material_ui/material_ui.dart';

import '../cover_transition.dart';
import 'out_in_cover_transition.dart';

class ZoomCoverTransition extends CoverTransition {
  const ZoomCoverTransition();

  @override
  String get id => 'zoom';

  @override
  Widget build(BuildContext context, CoverTransitionContext c) =>
      OutInCoverTransition(
        coverKey: c.coverKey,
        next: c.next,
        slide: false,
        leaveDuration: const Duration(milliseconds: 240),
        enterDuration: const Duration(milliseconds: 380),
        shift: 0,
        leaveScale: 1.14,
        enterScale: 0.82,
        child: c.child,
      );
}
