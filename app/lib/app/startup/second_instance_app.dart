// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 第二实例提示页：已有实例在运行时的最小界面（runApp 后即返回）。
///
/// runner 默认隐藏窗口常驻托盘，故这里先显示并缩为对话框尺寸再呈现；提示页
/// 保留原生标题栏，不做 `applyWindowDecor`（装饰只走首实例路径）。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../l10n/generated/app_localizations.dart';
import '../../theme/app_theme.dart';

/// 二次启动提示：自绘对话框卡片（无页面包裹感），窗口已缩为对话框尺寸。
class SecondInstanceApp extends StatelessWidget {
  const SecondInstanceApp({
    super.key,
    required this.title,
    required this.message,
    required this.okLabel,
    required this.locale,
  });

  final String title;
  final String message;
  final String okLabel;
  final Locale locale;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(AppPalette.dark, Brightness.dark),
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      home: _SecondInstanceCard(
        title: title,
        message: message,
        okLabel: okLabel,
      ),
    );
  }
}

class _SecondInstanceCard extends StatelessWidget {
  const _SecondInstanceCard({
    required this.title,
    required this.message,
    required this.okLabel,
  });

  final String title;
  final String message;
  final String okLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      backgroundColor: AppPalette.dark.surface,
      body: Center(
        child: Container(
          width: 360,
          padding: const EdgeInsets.fromLTRB(24, 22, 24, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Center(
                child: SizedBox(
                  width: 46,
                  height: 46,
                  child: CustomPaint(painter: _WarnPainter()),
                ),
              ),
              const SizedBox(height: 12),
              Center(
                child: Text(
                  title,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              Center(
                child: FilledButton(
                  onPressed: () => exit(0),
                  child: Text(okLabel),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 自绘警告图标：琥珀色三角 + 感叹号（不依赖字体图标，跨字体稳定）。
class _WarnPainter extends CustomPainter {
  const _WarnPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final tri = Path()
      ..moveTo(w / 2, h * 0.06)
      ..lineTo(w * 0.96, h * 0.92)
      ..lineTo(w * 0.04, h * 0.92)
      ..close();
    canvas.drawPath(
      tri,
      Paint()
        ..color = const Color(0xFFFFB300)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..strokeJoin = StrokeJoin.round,
    );
    final mark = Paint()
      ..color = const Color(0xFFFFB300)
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset(w / 2, h * 0.40), Offset(w / 2, h * 0.64), mark);
    canvas.drawCircle(
      Offset(w / 2, h * 0.75),
      1.6,
      Paint()..color = const Color(0xFFFFB300),
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
