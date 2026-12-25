// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../splash_screen.dart';

extension _SplashScreenBuild on _SplashScreenState {
  Widget _buildSplashScreen(BuildContext context) {
    _startAnimations();
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: scheme.surface,
      body: Stack(
        fit: StackFit.expand,
        children: [
          _buildGlow(scheme),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildLogo(),
                const SizedBox(height: 20),
                _buildBrand(
                  TextStyle(
                    // 启动页字标专用显示字体（可变字重，见 pubspec「Manrope」）。
                    fontFamily: 'Manrope',
                    fontVariations: const [FontVariation('wght', 700)],
                    fontSize: 34,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.5,
                    color: scheme.onSurface,
                  ),
                ),
                if (widget.engine == 'eraudio') ...[
                  const SizedBox(height: 18),
                  _buildEngineBadge(scheme),
                ],
              ],
            ),
          ),
          _buildFooter(scheme),
        ],
      ),
    );
  }

  /// 背景径向光晕（主色，静态，随入场淡入）。
  Widget _buildGlow(ColorScheme scheme) {
    return FadeTransition(
      opacity: Tween<double>(begin: 0, end: 1).animate(
        CurvedAnimation(
          parent: _intro,
          curve: const Interval(0, 0.55, curve: Curves.easeOut),
        ),
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(-0.7, -0.8),
            radius: 1.1,
            colors: [
              scheme.primary.withValues(alpha: 0.20),
              scheme.primary.withValues(alpha: 0.05),
              Colors.transparent,
            ],
            stops: const [0.0, 0.5, 1.0],
          ),
        ),
      ),
    );
  }

  Widget _buildLogo() {
    final rise = CurvedAnimation(
      parent: _intro,
      curve: const Interval(0, 0.5, curve: Curves.easeOutExpo),
    );
    return FadeTransition(
      opacity: Tween<double>(begin: 0, end: 1).animate(rise),
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.16),
          end: Offset.zero,
        ).animate(rise),
        child: const AppLogo(size: 72),
      ),
    );
  }

  Widget _buildBrand(TextStyle style) {
    return _StrokeRevealText(
      text: 'ArchoeraMvsync',
      style: style,
      intro: _intro,
    );
  }

  /// 引擎品牌行：自研内核（EraAudioSync）时展示「Powered by EraSync」。
  ///
  /// 与 Logo / 品牌名错开浮现（延迟入场），风格对齐底部小字（克制、大字距）；
  /// 标识为 [EtaMark.erasync]（圆角方 + 负形波形），随主题色着色。
  Widget _buildEngineBadge(ColorScheme scheme) {
    final appear = CurvedAnimation(
      parent: _intro,
      curve: const Interval(0.5, 0.95, curve: Curves.easeOut),
    );
    return FadeTransition(
      opacity: Tween<double>(begin: 0, end: 0.8).animate(appear),
      child: SlideTransition(
        position: Tween<Offset>(begin: const Offset(0, 0.5), end: Offset.zero)
            .animate(
              CurvedAnimation(
                parent: _intro,
                curve: const Interval(0.5, 0.95, curve: Curves.easeOutExpo),
              ),
            ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(EtaMark.erasync, size: 20, color: scheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Text(
              'Powered by EraSync',
              style: TextStyle(
                fontSize: 13,
                letterSpacing: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 底部小字：固定贴窗口最底（32px），延迟上滑渐显，终态约 0.4 透明度。
  Widget _buildFooter(ColorScheme scheme) {
    final fade = CurvedAnimation(
      parent: _intro,
      curve: const Interval(0.35, 0.85, curve: Curves.easeOut),
    );
    return Positioned(
      left: 0,
      right: 0,
      bottom: 32,
      child: FadeTransition(
        opacity: Tween<double>(begin: 0, end: 0.4).animate(fade),
        child: SlideTransition(
          position: Tween<Offset>(begin: const Offset(0, 0.6), end: Offset.zero)
              .animate(
                CurvedAnimation(
                  parent: _intro,
                  curve: const Interval(0.35, 0.85, curve: Curves.easeOutExpo),
                ),
              ),
          child: Text(
            'ArchoeraMvsync © BetaStudio2 · Powered by Flutter',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              letterSpacing: 2,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

/// 字标轮廓描边显现：沿 Manrope 字形路径逐段画出轮廓，再填充为实心。
///
/// 路径来自 [kSplashWordmarkGlyphs]（Manrope wght 700），因此动画是沿着每个
/// 字母的真实笔画推进，不是矩形或渐变擦除。
class _StrokeRevealText extends StatefulWidget {
  const _StrokeRevealText({
    required this.text,
    required this.style,
    required this.intro,
  });

  final String text;
  final TextStyle style;
  final Animation<double> intro;

  @override
  State<_StrokeRevealText> createState() => _StrokeRevealTextState();
}

class _StrokeRevealTextState extends State<_StrokeRevealText> {
  late TextPainter _layout;
  late Path _outline;
  late List<PathMetric> _metrics;
  late double _totalLength;
  late double _baseline;
  late double _scale;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  @override
  void didUpdateWidget(covariant _StrokeRevealText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        oldWidget.style.fontSize != widget.style.fontSize ||
        oldWidget.style.letterSpacing != widget.style.letterSpacing ||
        oldWidget.style.fontFamily != widget.style.fontFamily ||
        oldWidget.style.fontWeight != widget.style.fontWeight) {
      _layout.dispose();
      _prepare();
    }
  }

  @override
  void dispose() {
    _layout.dispose();
    super.dispose();
  }

  void _prepare() {
    final style = widget.style;
    _layout = TextPainter(
      text: TextSpan(text: widget.text, style: style),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    _baseline = _layout.computeDistanceToActualBaseline(
      TextBaseline.alphabetic,
    );
    _scale = (style.fontSize ?? 34) / kSplashWordmarkUnitsPerEm;

    final outline = Path();
    var cursor = 0.0;
    final spacingUnits = (style.letterSpacing ?? 0) / _scale;
    for (final glyph in kSplashWordmarkGlyphs) {
      outline.addPath(_parseSvgPath(glyph.path), Offset(cursor, 0));
      cursor += glyph.advance + spacingUnits;
    }
    _outline = outline;
    _metrics = outline.computeMetrics().toList(growable: false);
    _totalLength = _metrics.fold(0.0, (sum, metric) => sum + metric.length);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.text != kSplashWordmarkText) {
      return Text(widget.text, style: widget.style);
    }
    final color = widget.style.color ?? Colors.white;
    return Semantics(
      label: widget.text,
      child: ExcludeSemantics(
        child: AnimatedBuilder(
          animation: widget.intro,
          builder: (context, _) {
            final raw = ((widget.intro.value - 0.06) / 0.72).clamp(0.0, 1.0);
            final drawProgress = Curves.easeInOutCubic.transform(raw);
            final fillProgress = Curves.easeOutCubic.transform(
              ((raw - 0.8) / 0.2).clamp(0.0, 1.0),
            );
            return SizedBox(
              width: _layout.width,
              height: _layout.height,
              child: CustomPaint(
                painter: _WordmarkPainter(
                  outline: _outline,
                  metrics: _metrics,
                  totalLength: _totalLength,
                  drawProgress: drawProgress,
                  fillProgress: fillProgress,
                  baseline: _baseline,
                  scale: _scale,
                  color: color,
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

Path _parseSvgPath(String data) {
  final path = Path();
  final commandPattern = RegExp(r'([MLQZ])([^MLQZ]*)');
  final numberPattern = RegExp(r'-?\d+(?:\.\d+)?');
  for (final match in commandPattern.allMatches(data)) {
    final cmd = match.group(1)!;
    final nums = numberPattern
        .allMatches(match.group(2)!)
        .map((m) => double.parse(m.group(0)!))
        .toList(growable: false);
    switch (cmd) {
      case 'M':
        if (nums.length >= 2) path.moveTo(nums[0], nums[1]);
        for (var i = 2; i + 1 < nums.length; i += 2) {
          path.lineTo(nums[i], nums[i + 1]);
        }
      case 'L':
        for (var i = 0; i + 1 < nums.length; i += 2) {
          path.lineTo(nums[i], nums[i + 1]);
        }
      case 'Q':
        for (var i = 0; i + 3 < nums.length; i += 4) {
          path.quadraticBezierTo(
            nums[i],
            nums[i + 1],
            nums[i + 2],
            nums[i + 3],
          );
        }
      case 'Z':
        path.close();
    }
  }
  return path;
}

class _WordmarkPainter extends CustomPainter {
  const _WordmarkPainter({
    required this.outline,
    required this.metrics,
    required this.totalLength,
    required this.drawProgress,
    required this.fillProgress,
    required this.baseline,
    required this.scale,
    required this.color,
  });

  final Path outline;
  final List<PathMetric> metrics;
  final double totalLength;
  final double drawProgress;
  final double fillProgress;
  final double baseline;
  final double scale;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (drawProgress <= 0 && fillProgress <= 0) return;
    canvas.save();
    canvas.translate(0, baseline);
    canvas.scale(scale, -scale);

    if (fillProgress > 0) {
      canvas.drawPath(
        outline,
        Paint()
          ..style = PaintingStyle.fill
          ..color = color.withValues(alpha: fillProgress),
      );
    }

    final outlineAlpha = 1 - Curves.easeInCubic.transform(fillProgress);
    if (drawProgress > 0 && outlineAlpha > 0) {
      final strokePaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.25 / scale
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = color.withValues(alpha: outlineAlpha);

      if (drawProgress >= 1) {
        canvas.drawPath(outline, strokePaint);
      } else {
        final target = totalLength * drawProgress;
        final partial = Path();
        var remaining = target;
        Offset? tip;
        for (final metric in metrics) {
          if (remaining <= 0) break;
          final length = metric.length;
          if (remaining >= length) {
            partial.addPath(metric.extractPath(0, length), Offset.zero);
            remaining -= length;
          } else {
            partial.addPath(metric.extractPath(0, remaining), Offset.zero);
            final tangent = metric.getTangentForOffset(
              remaining.clamp(0.0, length),
            );
            tip = tangent?.position;
            remaining = 0;
          }
        }
        canvas.drawPath(partial, strokePaint);
        if (tip != null) {
          canvas.drawCircle(
            tip,
            5.5 / scale,
            Paint()..color = color.withValues(alpha: outlineAlpha * 0.16),
          );
          canvas.drawCircle(
            tip,
            2.2 / scale,
            Paint()..color = color.withValues(alpha: outlineAlpha),
          );
        }
      }
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _WordmarkPainter oldDelegate) =>
      oldDelegate.drawProgress != drawProgress ||
      oldDelegate.fillProgress != fillProgress ||
      oldDelegate.color != color ||
      oldDelegate.outline != outline;
}
