// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 歌词上下渐隐的两种实现回归：
///
/// - `lyricsEdgeFadeAt` 与 `LyricsEdgeFade` 的渐变停点严格一致（纯函数）；
/// - 环境变量 `ARCHOERA_LYRICS_FADE` 的解析；
/// - 物理墙逐行渐隐（零离屏层）确实把上下边缘的行画淡了，且不抛异常。
library;

import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:archoera_mvsync/services/lyrics/lyric_line.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_edge_fade.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_amll/lyrics_physics_wall.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_shared/lyrics_row_visual.dart';

const _boundaryKey = ValueKey('edge_fade_boundary');

List<LyricGroup> buildGroups(int count) => [
  for (var i = 0; i < count; i++)
    LyricGroup(
      original: LyricLine(timeMs: i * 1000, text: '第 $i 行'),
      endMs: (i + 1) * 1000,
    ),
];

Widget buildWall(List<LyricGroup> groups, int pos, {required bool edgeFade}) =>
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 400,
          height: 500,
          child: RepaintBoundary(
            key: _boundaryKey,
            child: AmllPhysicsWall(
              groups: groups,
              positionMs: pos,
              onSeek: (_) {},
              playing: false,
              edgeFade: edgeFade,
            ),
          ),
        ),
      ),
    );

/// 旧实现：外层 `ShaderMask`（`LyricsEdgeFade`）。
Widget buildShaderFadeWall(List<LyricGroup> groups, int pos) => MaterialApp(
  home: Scaffold(
    body: SizedBox(
      width: 400,
      height: 500,
      child: RepaintBoundary(
        key: _boundaryKey,
        child: LyricsEdgeFade(
          child: AmllPhysicsWall(
            groups: groups,
            positionMs: pos,
            onSeek: (_) {},
            playing: false,
          ),
        ),
      ),
    ),
  ),
);

Future<List<int>> captureRgba(WidgetTester tester) async {
  final boundary =
      tester.renderObject(find.byKey(_boundaryKey)) as RenderRepaintBoundary;
  final img = await tester.runAsync(() => boundary.toImage());
  if (img == null) fail('screenshot failed (runAsync returned null)');
  final data = await tester.runAsync(
    () => img.toByteData(format: ui.ImageByteFormat.rawRgba),
  );
  if (data == null) fail('toByteData failed (runAsync returned null)');
  return data.buffer.asUint8List();
}

void main() {
  group('lyricsRowEdgeAlpha', () {
    test('a row partially outside the viewport is hidden instead of hard-clipped', () {
      // 行块越出顶部 / 底部：整行暂隐，避免在裁切处露出半个字形。
      expect(lyricsRowEdgeAlpha(top: -10, bottom: 30, viewHeight: 500, edgeFade: true), 0.0);
      expect(lyricsRowEdgeAlpha(top: 480, bottom: 520, viewHeight: 500, edgeFade: true), 0.0);
    });

    test('a fully visible row uses its outer edges, not its center', () {
      // 完全在视口内的行：取上下缘曲线的较小值。
      final topRow = lyricsRowEdgeAlpha(top: 0, bottom: 40, viewHeight: 500, edgeFade: true);
      // 上缘落在 0（曲线为 0），故整行按较暗的下缘取 0。
      expect(topRow, closeTo(lyricsEdgeFadeAt(0), 1e-9));
      final upper = lyricsRowEdgeAlpha(top: 20, bottom: 60, viewHeight: 500, edgeFade: true);
      expect(upper, closeTo(lyricsEdgeFadeAt(20 / 500), 1e-9));
      final mid = lyricsRowEdgeAlpha(top: 200, bottom: 240, viewHeight: 500, edgeFade: true);
      expect(mid, 1.0);
      // 下缘贴到视口底（曲线为 0）同样整行取 0；不贴边的行按外缘取较暗一侧。
      final bottomRow = lyricsRowEdgeAlpha(top: 450, bottom: 500, viewHeight: 500, edgeFade: true);
      expect(bottomRow, closeTo(lyricsEdgeFadeAt(1.0), 1e-9));
      final lower = lyricsRowEdgeAlpha(top: 400, bottom: 440, viewHeight: 500, edgeFade: true);
      expect(lower, closeTo(lyricsEdgeFadeAt(440 / 500), 1e-9));
    });

    test('disabled fade returns 1 and zero height is safe', () {
      expect(lyricsRowEdgeAlpha(top: 10, bottom: 40, viewHeight: 500, edgeFade: false), 1.0);
      expect(lyricsRowEdgeAlpha(top: 10, bottom: 40, viewHeight: 0, edgeFade: true), 1.0);
    });
  });

  group('lyricsEdgeFadeAt', () {
    test('stops match the LyricsEdgeFade gradient', () {
      // stops [0, .05, .10, .75, .85, 1.0] / alphas [0, .6, 1, 1, .6, 0]
      expect(lyricsEdgeFadeAt(0), closeTo(0.0, 1e-9));
      expect(lyricsEdgeFadeAt(0.05), closeTo(0.6, 1e-9));
      expect(lyricsEdgeFadeAt(0.10), closeTo(1.0, 1e-9));
      expect(lyricsEdgeFadeAt(0.40), closeTo(1.0, 1e-9));
      expect(lyricsEdgeFadeAt(0.75), closeTo(1.0, 1e-9));
      expect(lyricsEdgeFadeAt(0.85), closeTo(0.6, 1e-9));
      expect(lyricsEdgeFadeAt(1.0), closeTo(0.0, 1e-9));
    });

    test('out of range values are clamped and the middle segment is monotonic', () {
      expect(lyricsEdgeFadeAt(-1), 0.0);
      expect(lyricsEdgeFadeAt(2), 0.0);
      var prev = -1.0;
      for (var t = 0.0; t <= 0.1001; t += 0.01) {
        final v = lyricsEdgeFadeAt(t);
        expect(v, greaterThanOrEqualTo(prev - 1e-9));
        prev = v;
      }
      prev = 1.1;
      for (var t = 0.85; t <= 1.0001; t += 0.01) {
        final v = lyricsEdgeFadeAt(t);
        expect(v, lessThanOrEqualTo(prev + 1e-9));
        prev = v;
      }
    });

    test('env var parsing', () {
      // 默认 = 逐行 alpha（零离屏层）；`shader` 是显式回退。
      expect(lyricsEdgeFadeModeFrom(null), LyricsEdgeFadeMode.wall);
      expect(lyricsEdgeFadeModeFrom(''), LyricsEdgeFadeMode.wall);
      expect(lyricsEdgeFadeModeFrom('shader'), LyricsEdgeFadeMode.shader);
      expect(lyricsEdgeFadeModeFrom('mask'), LyricsEdgeFadeMode.shader);
      expect(lyricsEdgeFadeModeFrom('wall'), LyricsEdgeFadeMode.wall);
      expect(lyricsEdgeFadeModeFrom(' WALL '), LyricsEdgeFadeMode.wall);
      expect(lyricsEdgeFadeModeFrom('perline'), LyricsEdgeFadeMode.wall);
      expect(lyricsEdgeFadeModeFrom('off'), LyricsEdgeFadeMode.off);
      expect(lyricsEdgeFadeModeFrom('none'), LyricsEdgeFadeMode.off);
      expect(lyricsEdgeFadeModeFrom('0'), LyricsEdgeFadeMode.off);
      expect(lyricsEdgeFadeModeFrom('whatever'), LyricsEdgeFadeMode.wall);
      expect(defaultLyricsEdgeFadeMode, LyricsEdgeFadeMode.wall);
    });

    test('effective implementation: the settings preference applies and the env var can override it', () {
      final env = lyricsEdgeFadeEnvOverride;
      // 未设环境变量（常规测试/正常启动）时按设置值；设了则以环境变量为准。
      expect(
        resolveLyricsEdgeFadeMode('shader'),
        env ?? LyricsEdgeFadeMode.shader,
      );
      expect(resolveLyricsEdgeFadeMode('off'), env ?? LyricsEdgeFadeMode.off);
      expect(resolveLyricsEdgeFadeMode(null), env ?? LyricsEdgeFadeMode.wall);
      expect(
        resolveLyricsEdgeFadeMode('bogus'),
        env ?? LyricsEdgeFadeMode.wall,
      );
    });
  });

  testWidgets('per-line fade dims the top and bottom edge rows (the zero offscreen layer path works)', (tester) async {
    final groups = buildGroups(20);

    await tester.pumpWidget(buildWall(groups, 10000, edgeFade: false));
    await tester.pumpAndSettle();
    final plain = await captureRgba(tester);

    await tester.pumpWidget(buildWall(groups, 10000, edgeFade: true));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final faded = await captureRgba(tester);

    expect(faded.length, plain.length);
    var sum = 0;
    var maxD = 0;
    var changed = 0;
    for (var i = 0; i < plain.length; i++) {
      final d = (plain[i] - faded[i]).abs();
      sum += d;
      if (d > maxD) maxD = d;
      if (d > 8) changed++;
    }
    final mean = sum / plain.length;
    // ignore: avoid_print
    print(
      'edge-fade pixel diff mean=${mean.toStringAsFixed(2)} '
      'max=$maxD changedPx=$changed',
    );
    expect(maxD, greaterThan(16), reason: 'per-line fade should clearly change the opacity of the top and bottom edge rows');
    expect(changed, greaterThan(0));
  });

  testWidgets('visual comparison: per-line fade vs ShaderMask (only the edge bands differ)', (tester) async {
    final groups = buildGroups(20);

    await tester.pumpWidget(buildShaderFadeWall(groups, 10000));
    await tester.pumpAndSettle();
    final shader = await captureRgba(tester);

    await tester.pumpWidget(buildWall(groups, 10000, edgeFade: true));
    await tester.pumpAndSettle();
    final wall = await captureRgba(tester);

    var sum = 0;
    var over32 = 0;
    var maxD = 0;
    final n = shader.length ~/ 4;
    for (var i = 0; i < shader.length; i += 4) {
      var d = 0;
      for (var c = 0; c < 4; c++) {
        final v = (shader[i + c] - wall[i + c]).abs();
        if (v > d) d = v;
      }
      sum += d;
      if (d > 32) over32++;
      if (d > maxD) maxD = d;
    }
    final mean = sum / n;
    final pct = over32 * 100 / n;
    // ignore: avoid_print
    print(
      'wall-vs-shader mean=${mean.toStringAsFixed(2)} '
      'over32=${pct.toStringAsFixed(2)}% max=$maxD',
    );
    // 只要求「不是整体变暗/变亮」：逐行模式是阶梯式，边缘带必然有差，
    // 但全画面平均差应远小于「少画一半文字」那种量级。
    expect(mean, lessThanOrEqualTo(6), reason: 'measured mean=$mean');
    expect(pct, lessThanOrEqualTo(12), reason: 'measured over32=$pct%');
  });

  testWidgets('the middle of the fade curve (near the active line) is unaffected', (tester) async {
    final groups = buildGroups(20);
    await tester.pumpWidget(buildWall(groups, 10000, edgeFade: false));
    await tester.pumpAndSettle();
    final plain = await captureRgba(tester);
    await tester.pumpWidget(buildWall(groups, 10000, edgeFade: true));
    await tester.pumpAndSettle();
    final faded = await captureRgba(tester);

    // 视口高 500：中心 40%~60% 落在曲线 100% 区间，应逐像素一致。
    const w = 400;
    const h = 500;
    final fromRow = (h * 0.40).round();
    final toRow = (h * 0.60).round();
    var maxD = 0;
    for (var y = fromRow; y < toRow; y++) {
      for (var x = 0; x < w; x++) {
        final i = (y * w + x) * 4;
        for (var c = 0; c < 4; c++) {
          final d = (plain[i + c] - faded[i + c]).abs();
          if (d > maxD) maxD = d;
        }
      }
    }
    expect(maxD, lessThanOrEqualTo(2), reason: 'the mid-section fade should stay at 1, measured delta $maxD');
  });
}
