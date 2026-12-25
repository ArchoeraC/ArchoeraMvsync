// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// `cassette`：盒式磁带外壳；固定外壳/卷带动画，封面贴纸不随鼓点放大。
library;

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'player_cover_style.dart';

class CassettePlayerCoverStyle extends PlayerCoverStyle {
  const CassettePlayerCoverStyle();

  /// 卷带轴心旋转周期。
  static const Duration reelPeriod = Duration(seconds: 3);

  @override
  String get id => 'cassette';

  @override
  bool get beatResponsive => false;

  /// 磁体外壳宽 = 基尺寸 × 1.26，高 = 宽 / 1.58（见 [_CassetteCover]）。
  @override
  PlayerCoverRingOutline ringOutline(double size) {
    final w = size * 1.26;
    return PlayerCoverRingOutline(
      size: Size(w, w / 1.58),
      cornerRadius: w * 0.045,
    );
  }

  @override
  Widget buildArtwork(BuildContext context, PlayerCoverStyleContext c) {
    return _CassetteCover(size: c.size, playing: c.playing, artwork: c.artwork);
  }
}

class _CassetteCover extends StatefulWidget {
  const _CassetteCover({
    required this.size,
    required this.playing,
    required this.artwork,
  });

  final double size;
  final bool playing;
  final Widget artwork;

  @override
  State<_CassetteCover> createState() => _CassetteCoverState();
}

class _CassetteCoverState extends State<_CassetteCover>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: CassettePlayerCoverStyle.reelPeriod,
    );
    if (widget.playing) _ctrl.repeat();
  }

  @override
  void didUpdateWidget(_CassetteCover old) {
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
    final w = widget.size * 1.26;
    final h = w / 1.58;
    return SizedBox(
      width: w,
      height: h,
      child: CustomPaint(
        painter: _CassetteShellPainter(),
        child: Stack(
          children: [
            Positioned(
              left: w * 0.08,
              right: w * 0.08,
              top: h * 0.075,
              height: h * 0.46,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(w * 0.035),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    widget.artwork,
                    DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.22),
                          width: 1,
                        ),
                        borderRadius: BorderRadius.circular(w * 0.035),
                      ),
                    ),
                    Positioned(
                      left: w * 0.025,
                      top: h * 0.03,
                      child: Container(
                        padding: EdgeInsets.symmetric(
                          horizontal: w * 0.02,
                          vertical: h * 0.008,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.82),
                          borderRadius: BorderRadius.circular(w * 0.012),
                        ),
                        child: Text(
                          'A',
                          style: TextStyle(
                            color: const Color(0xFF202024),
                            fontSize: w * 0.055,
                            fontWeight: FontWeight.w800,
                            height: 1,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Positioned(
              left: w * 0.17,
              right: w * 0.17,
              bottom: h * 0.115,
              height: h * 0.30,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: const Color(0xFF0B0B0D).withValues(alpha: 0.88),
                  borderRadius: BorderRadius.circular(h * 0.06),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.12),
                  ),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    _reel(w, h),
                    Container(
                      width: w * 0.05,
                      height: h * 0.14,
                      color: Colors.white.withValues(alpha: 0.08),
                    ),
                    _reel(w, h),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _reel(double w, double h) {
    final d = h * 0.24;
    return RotationTransition(
      turns: _ctrl,
      child: CustomPaint(size: Size.square(d), painter: _CassetteReelPainter()),
    );
  }
}

class _CassetteShellPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final r = w * 0.045;
    final path = Path()
      ..moveTo(r, 0)
      ..lineTo(w - r, 0)
      ..lineTo(w, r)
      ..lineTo(w, h - r * 0.6)
      ..lineTo(w - r * 0.6, h)
      ..lineTo(r * 0.6, h)
      ..lineTo(0, h - r * 0.6)
      ..lineTo(0, r)
      ..close();
    final body = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: const [Color(0xFF34343A), Color(0xFF1D1D21), Color(0xFF151518)],
      ).createShader(Offset.zero & size);
    canvas.drawShadow(path, Colors.black.withValues(alpha: 0.55), 18, false);
    canvas.drawPath(path, body);
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = Colors.white.withValues(alpha: 0.16),
    );
    final inner = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(w * 0.045, h * 0.045, w * 0.91, h * 0.91),
          Radius.circular(r * 0.7),
        ),
      );
    canvas.drawPath(
      inner,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = Colors.white.withValues(alpha: 0.07),
    );
    final screw = Paint()..color = Colors.white.withValues(alpha: 0.28);
    for (final p in [
      Offset(w * 0.055, h * 0.08),
      Offset(w * 0.945, h * 0.08),
      Offset(w * 0.055, h * 0.90),
      Offset(w * 0.945, h * 0.90),
    ]) {
      canvas.drawCircle(p, w * 0.012, screw);
      canvas.drawCircle(
        p,
        w * 0.012,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.8
          ..color = Colors.black.withValues(alpha: 0.5),
      );
    }
    canvas.drawRect(
      Rect.fromLTWH(w * 0.06, h * 0.945, w * 0.88, h * 0.022),
      Paint()..color = Colors.black.withValues(alpha: 0.35),
    );
    canvas.drawLine(
      Offset(w * 0.5, h * 0.86),
      Offset(w * 0.5, h * 0.94),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.08)
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_CassetteShellPainter oldDelegate) => false;
}

class _CassetteReelPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = size.width / 2;
    canvas.drawCircle(c, r, Paint()..color = const Color(0xFF1A1410));
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = const Color(0xFF6B5542),
    );
    final hub = r * 0.58;
    canvas.drawCircle(c, hub, Paint()..color = const Color(0xFFDADDE4));
    canvas.drawCircle(
      c,
      hub,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = Colors.black.withValues(alpha: 0.35),
    );
    final tooth = Paint()..color = const Color(0xFF22242A);
    for (var i = 0; i < 6; i++) {
      final a = i * math.pi / 3;
      final p = c + Offset(math.cos(a), math.sin(a)) * (hub * 0.62);
      canvas.drawCircle(p, hub * 0.16, tooth);
    }
    canvas.drawCircle(c, hub * 0.22, tooth);
  }

  @override
  bool shouldRepaint(_CassetteReelPainter oldDelegate) => false;
}
