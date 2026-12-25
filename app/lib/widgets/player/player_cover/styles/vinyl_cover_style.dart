// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// `vinyl`：黑胶唱片外壳；盘面与封面贴纸一起低速旋转，唱片本身不随鼓点放大。
library;

import 'package:material_ui/material_ui.dart';

import 'player_cover_style.dart';

class VinylPlayerCoverStyle extends PlayerCoverStyle {
  const VinylPlayerCoverStyle();

  /// 旋转周期（24 秒/圈，低速）。
  static const Duration spinPeriod = Duration(seconds: 24);

  @override
  String get id => 'vinyl';

  @override
  bool get beatResponsive => false;

  /// 黑胶盘面直径 = 基尺寸 × 1.08（见 [_VinylCover]）。
  @override
  PlayerCoverRingOutline ringOutline(double size) {
    final d = size * 1.08;
    return PlayerCoverRingOutline(size: Size.square(d), cornerRadius: d / 2);
  }

  @override
  Widget buildArtwork(BuildContext context, PlayerCoverStyleContext c) {
    return _VinylCover(
      size: c.size,
      playing: c.playing,
      artwork: _artworkSized(c),
    );
  }
}

class _VinylCover extends StatefulWidget {
  const _VinylCover({
    required this.size,
    required this.playing,
    required this.artwork,
  });

  final double size;
  final bool playing;
  final Widget artwork;

  @override
  State<_VinylCover> createState() => _VinylCoverState();
}

Widget _artworkSized(PlayerCoverStyleContext c) {
  return ClipOval(
    child: SizedBox(
      width: c.size * 0.62,
      height: c.size * 0.62,
      child: c.artwork,
    ),
  );
}

class _VinylCoverState extends State<_VinylCover>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: VinylPlayerCoverStyle.spinPeriod,
    );
    if (widget.playing) _ctrl.repeat();
  }

  @override
  void didUpdateWidget(_VinylCover old) {
    super.didUpdateWidget(old);
    if (widget.playing != old.playing) {
      if (widget.playing) {
        _ctrl.repeat();
      } else {
        _ctrl.stop();
      }
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.size;
    final discSize = s * 1.08;
    return SizedBox(
      width: discSize,
      height: discSize,
      child: RotationTransition(
        turns: _ctrl,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Container(
              width: discSize,
              height: discSize,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: const Color(0xFF111111),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.45),
                    blurRadius: 28,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
              child: CustomPaint(painter: _VinylGroovesPainter()),
            ),
            widget.artwork,
            Container(
              width: s * 0.055,
              height: s * 0.055,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                color: Color(0xFF2A2A2A),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 黑胶纹路：半径限制在盘面内部（远小于盘缘，不越出唱片轮廓）。
class _VinylGroovesPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final r = size.width / 2;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = Colors.white.withValues(alpha: 0.08);
    for (var i = 1; i <= 8; i++) {
      canvas.drawCircle(center, r * (0.62 + i * 0.04), paint);
    }
  }

  @override
  bool shouldRepaint(_VinylGroovesPainter oldDelegate) => false;
}
