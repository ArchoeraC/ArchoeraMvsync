// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 流沙背景冒烟测试：测试环境（着色器回退）下构建/动画/静态模式无异常，
/// 以及播放页预览门控行为。
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/stores/app_prefs.dart';
import 'package:archoera_mvsync/widgets/player/background/blurred_cover.dart';
import 'package:archoera_mvsync/widgets/player/background/player_background.dart';
import 'package:archoera_mvsync/widgets/player/background/titanium_background.dart';

Future<String> _writeTempCover() async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final paint = Paint()
    ..shader = ui.Gradient.linear(Offset.zero, const Offset(64, 64), const [
      Color(0xFFFF3B30),
      Color(0xFF0088FF),
    ]);
  canvas.drawRect(const Rect.fromLTWH(0, 0, 64, 64), paint);
  final img = await recorder.endRecording().toImage(64, 64);
  final data = await img.toByteData(format: ui.ImageByteFormat.png);
  final file = File('${Directory.systemTemp.path}/titanium_test_cover.png');
  await file.writeAsBytes(data!.buffer.asUint8List());
  return file.path;
}

Widget _wrap(Widget child) => ProviderScope(
  child: MaterialApp(
    home: Scaffold(body: SizedBox(width: 400, height: 300, child: child)),
  ),
);

class _StubPrefs extends AppPrefsNotifier {
  _StubPrefs(this.value);

  AppPrefs value;

  @override
  AppPrefs build() => value;
}

Widget _wrapPrefs(AppPrefs prefs, Widget child) {
  final container = ProviderContainer(
    overrides: [appPrefsProvider.overrideWith(() => _StubPrefs(prefs))],
  );
  addTearDown(container.dispose);
  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp(home: Scaffold(body: child)),
  );
}

void main() {
  testWidgets('builds without artwork and does not throw', (tester) async {
    await tester.pumpWidget(_wrap(const TitaniumBackground()));
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);
    expect(find.byType(TitaniumBackground), findsOneWidget);
  });

  testWidgets('keeps animating with artwork and does not throw', (tester) async {
    late final String path;
    await tester.runAsync(() async {
      path = await _writeTempCover();
      final stream = FileImage(File(path)).resolve(ImageConfiguration.empty);
      final c = Completer<void>();
      stream.addListener(ImageStreamListener((_, _) => c.complete()));
      await c.future;
    });

    await tester.pumpWidget(
      _wrap(
        TitaniumBackground(
          cover: 'file://$path',
          flowSpeed: 4,
          hasLyric: true,
        ),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(tester.takeException(), isNull);
    expect(find.byType(CustomPaint), findsWidgets);
  });

  testWidgets('performance mode (animate=false) starts no animation and does not throw', (tester) async {
    late final String path;
    await tester.runAsync(() async {
      path = await _writeTempCover();
    });
    await tester.pumpWidget(
      _wrap(TitaniumBackground(cover: 'file://$path', animate: false)),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('a still frame does not throw while paused and frozen', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const TitaniumBackground(
          cover: '/tmp/cover.jpg',
          playing: false,
          freezeOnPause: true,
        ),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('player quicksand not ready: shows a blurred artwork preview first without heavy effects', (tester) async {
    await tester.pumpWidget(
      _wrapPrefs(
        AppPrefs(initialData: {playerBgTypeKey: 'titanium'}),
        const PlayerBackground(cover: '/tmp/cover.jpg', active: false),
      ),
    );
    expect(find.byType(BlurredCover), findsOneWidget);
    expect(find.byType(TitaniumBackground), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('player quicksand ready: heavy effects mount two frames after active', (tester) async {
    await tester.pumpWidget(
      _wrapPrefs(
        AppPrefs(initialData: {playerBgTypeKey: 'titanium'}),
        const PlayerBackground(cover: '/tmp/cover.jpg', active: true),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.byType(TitaniumBackground), findsOneWidget);
    expect(find.byType(BlurredCover), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
