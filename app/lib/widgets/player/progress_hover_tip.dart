// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 进度条悬停时间提示的共用零件（播放条整条填充样式 / 全屏播放器细进度条
/// 共用）：时间 +（可选）歌词的单行气泡，以及气泡的定位委托。
///
/// 气泡由调用方渲染在最近 Overlay 中（`OverlayPortal`），因此可以溢出进度
/// 条自身盒、落在轨道/播放条上方，且不改变容器高度。
library;

import 'package:material_ui/material_ui.dart';

/// 气泡底边与轨道顶边之间的间距。
const double kProgressTipTrackGap = 10;

/// 时间 +（可选）歌词的单行气泡。
Widget progressHoverTipBubble(ColorScheme scheme, String time, String? lyric) {
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: scheme.inverseSurface.withValues(alpha: 0.9),
      borderRadius: BorderRadius.circular(4),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          time,
          style: TextStyle(fontSize: 10, color: scheme.onInverseSurface),
        ),
        if (lyric != null) ...[
          const SizedBox(width: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 200),
            child: Text(
              lyric,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10,
                color: scheme.onInverseSurface.withValues(alpha: 0.75),
              ),
            ),
          ),
        ],
      ],
    ),
  );
}

/// 悬停时间气泡定位：以指针 x 居中，并夹取在盒宽内，避免贴边被裁。
///
/// 气泡宽度由内容（时间 + 可能的一行歌词）决定，故不能在外部预设偏移，
/// 交由布局委托按实际子尺寸回正；垂直方向让气泡底边落在 [trackTop] 上方
/// [kProgressTipTrackGap] 处（允许为负，气泡落在盒顶之上，由 Overlay 承载）。
class ProgressHoverTipLayout extends SingleChildLayoutDelegate {
  const ProgressHoverTipLayout({required this.dx, required this.trackTop});

  /// 指针相对本组件左缘的 x。
  final double dx;

  /// 轨道（或播放条）顶边相对本组件顶部的 y。
  final double trackTop;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final maxLeft = (size.width - childSize.width).clamp(0.0, double.infinity);
    final left = (dx - childSize.width / 2).clamp(0.0, maxLeft);
    final top = trackTop - kProgressTipTrackGap - childSize.height;
    return Offset(left, top);
  }

  @override
  bool shouldRelayout(ProgressHoverTipLayout oldDelegate) =>
      oldDelegate.dx != dx || oldDelegate.trackTop != trackTop;
}
