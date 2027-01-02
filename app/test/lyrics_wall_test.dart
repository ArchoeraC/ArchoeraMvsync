// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 新一代四层歌词墙的回归测试：
/// 时间轴（预滚/间奏/逐字提前）、几何（中心/可见窗口）、运动（单一滚动
/// 偏移 + 刚性行距）与渲染档位切换。
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart'
    show PointerDeviceKind, PointerScrollEvent;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:archoera_mvsync/services/lyrics/lyric_line.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_shared/lyrics_layout.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_amll/lyrics_physics_wall.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_wall/lyrics_wall.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_wall/wall_geometry.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_wall/wall_motion.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_wall/wall_timeline.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_wall/wall_tuning.dart';


/// 用与歌词墙相同的文本样式实测一行文本的自然宽度（不依赖测试字体的
/// 固定字宽假设）。
double measureTextWidth(
  String text, {
  required double fontSize,
  FontWeight fontWeight = FontWeight.w600,
}) {
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        fontSize: fontSize,
        fontWeight: fontWeight,
        height: kLyricLineHeightEm,
      ),
    ),
    textDirection: TextDirection.ltr,
    textScaler: TextScaler.noScaling,
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}

List<LyricGroup> buildGroups(
  int count, {
  int stepMs = 1000,
  int durationMs = 1000,
}) => [
  for (var i = 0; i < count; i++)
    LyricGroup(
      original: LyricLine(timeMs: i * stepMs, text: '第 $i 行'),
      endMs: i * stepMs + durationMs,
    ),
];

Widget buildWall(
  List<LyricGroup> groups,
  int pos, {
  bool playing = false,
  double width = 400,
  double height = 500,
  WallBlurQuality blurQuality = WallBlurQuality.auto,
  ValueChanged<int>? onSeek,
}) => MaterialApp(
  home: Scaffold(
    body: SizedBox(
      width: width,
      height: height,
      child: LyricsWall(
        groups: groups,
        positionMs: pos,
        playing: playing,
        blurQuality: blurQuality,
        onSeek: onSeek ?? (_) {},
      ),
    ),
  ),
);

Future<void> settle(WidgetTester tester, {int frames = 90}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void main() {
  group('WallTimeline', () {
    test('strict override and background line priority', () {
      final timeline = WallTimeline.build([
        const LyricGroup(
          original: LyricLine(timeMs: 0, text: '主行'),
          endMs: 1000,
        ),
        const LyricGroup(
          original: LyricLine(timeMs: 0, text: '背景'),
          endMs: 1000,
          isBG: true,
        ),
      ]);
      expect(timeline.activeAt(500), 0);
      expect(timeline.activeAt(1500), -1);
    });

    test('a background-only override takes over the highlight', () {
      final timeline = WallTimeline.build([
        const LyricGroup(
          original: LyricLine(timeMs: 0, text: '背景'),
          endMs: 1000,
          isBG: true,
        ),
      ]);
      expect(timeline.activeAt(500), 0);
    });

    test('pre-roll starts 600 ms before the line gap', () {
      final timeline = WallTimeline.build([
        const LyricGroup(
          original: LyricLine(timeMs: 0, text: '前'),
          endMs: 1000,
        ),
        const LyricGroup(
          original: LyricLine(timeMs: 3000, text: '后'),
          endMs: 4000,
        ),
      ]);
      expect(timeline.lines[1].scrollStartMs, 2400);
      expect(timeline.scrollAt(2500), 1);
      expect(timeline.activeAt(2500), -1);
    });

    test('a long gap is detected as an interlude and it stops on the line before it', () {
      final timeline = WallTimeline.build([
        const LyricGroup(
          original: LyricLine(timeMs: 0, text: '前'),
          endMs: 1000,
        ),
        const LyricGroup(
          original: LyricLine(timeMs: 12000, text: '后'),
          endMs: 13000,
        ),
      ]);
      final idx = timeline.interludeAt(5000);
      expect(idx, 0);
      expect(timeline.interludes[idx].anchorIndex, 0);
      expect(timeline.anchorAt(pos: 5000, previous: 0, seek: false), 0);
    });

    test('a syllable line highlights 500 ms before the next line starts', () {
      final timeline = WallTimeline.build([
        const LyricGroup(
          original: LyricLine(timeMs: 0, text: '前'),
          endMs: 1000,
        ),
        const LyricGroup(
          original: LyricLine(timeMs: 1000, text: '逐字'),
          endMs: 2000,
          fragments: [
            LyricFragment(text: '逐', startMs: 0, durationMs: 500),
            LyricFragment(text: '字', startMs: 500, durationMs: 500),
          ],
        ),
      ]);
      expect(timeline.highlightAt(600, wordSweep: false), 0);
      expect(timeline.highlightAt(600, wordSweep: true), 1);
    });
  });

  group('WallGeometry', () {
    test('centers accumulate half heights and line gaps', () {
      final groups = buildGroups(3);
      final g = WallGeometry(
        groups: groups,
        style: const WallGeometryStyle(fontSize: 18, maxWidth: 300),
      );
      final gap = 18 * 1.0;
      expect(g.centers[0], closeTo(g.heights[0] / 2, 0.01));
      expect(
        g.centers[1],
        closeTo(g.centers[0] + g.heights[0] / 2 + gap + g.heights[1] / 2, 0.01),
      );
    });

    test('maxLineScale reserves room for the focused scale so a near-full line wraps', () {
      const text = "When you hold me when I'm crashing hard";
      const fontSize = 16.0;
      final intrinsic = measureTextWidth(text, fontSize: fontSize);
      // 原始宽度只留 1% 余量：未聚焦能放下，聚焦放大 1.06 倍后必然溢出。
      final maxWidth = intrinsic * 1.01;
      final group = LyricGroup(
        original: const LyricLine(timeMs: 0, text: text),
        endMs: 5000,
      );
      final plain = WallGeometry(
        groups: [group],
        style: WallGeometryStyle(
          fontSize: fontSize,
          maxWidth: maxWidth,
          maxLineScale: 1.0,
        ),
      );
      final focused = WallGeometry(
        groups: [group],
        style: WallGeometryStyle(
          fontSize: fontSize,
          maxWidth: maxWidth,
          maxLineScale: kWallMaxLineScale,
        ),
      );
      plain.measureRange(0, 1);
      focused.measureRange(0, 1);
      expect(
        focused.style.lineMaxWidth(group),
        closeTo(maxWidth / kWallMaxLineScale, 1e-6),
      );
      expect(focused.heights[0], greaterThan(plain.heights[0]));
    });

    test('the visible window covers the area around the anchor', () {
      final g = WallGeometry(
        groups: buildGroups(30),
        style: const WallGeometryStyle(fontSize: 18, maxWidth: 300),
      );
      final offset = g.targetOffset(15, 500, 0.5);
      final (s, e) = g.visibleRange(
        offset: offset,
        viewHeight: 500,
        margin: 180,
      );
      expect(s, lessThan(15));
      expect(e, greaterThan(15));
      expect(e - s, lessThan(30));
    });
  });

  test('the wall offset converges monotonically and never overshoots on the way back', () {
    final motion = WallSmoother();
    for (final target in [-900.0, 80.0]) {
      for (var i = 0; i < 180; i++) {
        final before = motion.value;
        motion.step(target, 1 / 60, 0.13);
        expect(
          motion.value,
          inInclusiveRange(math.min(before, target), math.max(before, target)),
        );
      }
      expect(motion.value, target);
    }
  });

  group('WallVisuals', () {
    test('the active line keeps its scale without pushing neighboring lines away', () {
      final v = WallVisuals();
      v.ensureRange(from: 0, to: 6, active: 1, blurTarget: (_) => 0);
      // 激活行整行放大 6%；开启非激活行缩小时，非激活行缩到 0.97。
      expect(v.scaleAt(1, enableScale: false), closeTo(1.06, 1e-9));
      expect(v.scaleAt(0, enableScale: false), closeTo(1, 1e-9));
      expect(v.scaleAt(1, enableScale: true), closeTo(1.06, 1e-9));
      expect(v.scaleAt(0, enableScale: true), closeTo(0.97, 1e-9));
    });

    test('the scale horizontal anchor follows the declarative alignment', () {
      expect(
        wallScaleAnchorX(align: TextAlign.left, width: 500, contentInset: 24),
        closeTo(12, 1e-9),
      );
      expect(
        wallScaleAnchorX(align: TextAlign.right, width: 500, contentInset: 24),
        closeTo(488, 1e-9),
      );
      expect(
        wallScaleAnchorX(align: TextAlign.center, width: 500, contentInset: 24),
        closeTo(250, 1e-9),
      );
    });

    test('the vertical scale anchor is continuous at the anchor position with no snap-back jump', () {
      double anchor(double cy, {double align = 0.5}) =>
          wallScaleAnchorY(cy: cy, height: 60, viewHeight: 500, align: align);

      // 锚定位置（默认 0.5 = 视口中心）缩放回到行中心。
      expect(anchor(250), closeTo(250, 1e-9));
      // 远离锚定位置时仍朝向视口边缘锚定，避免放大被裁切。
      expect(anchor(100), closeTo(70, 1e-9));
      expect(anchor(400), closeTo(430, 1e-9));

      // 跨过锚定位置时不得出现台阶：旧实现按正负硬切，会在一帧内跳 60px。
      for (var cy = 248.0; cy <= 252.0; cy += 0.25) {
        expect(
          (anchor(cy) - anchor(cy - 0.25)).abs(),
          lessThan(0.5),
          reason: 'the anchor jumps at cy=$cy',
        );
      }

      // 非居中锚定时同样连续（旧实现固定以视口中心为翻转点）。
      expect(anchor(150, align: 0.3), closeTo(150, 1e-9));
      for (var cy = 148.0; cy <= 152.0; cy += 0.25) {
        expect(
          (anchor(cy, align: 0.3) - anchor(cy - 0.25, align: 0.3)).abs(),
          lessThan(0.5),
          reason: 'the anchor jumps at cy=$cy with align=0.3',
        );
      }
    });

    test('rows entering the window snap into the target transition state', () {
      final v = WallVisuals();
      v.ensureRange(from: 3, to: 6, active: 4, blurTarget: (i) => 1.0);
      expect(v.fadeAt(4), 1);
      expect(v.fadeAt(3), 0);
      expect(v.fadeAt(5), 0);
      expect(v.blurAt(5), 1);
    });
  });

  group('LyricsWall', () {
    for (final amll in [false, true]) {
      testWidgets('wrapping and translation of unplayed lines keep their net spacing while narrowing and widening repeatedly amll=$amll', (tester) async {
        final groups = [
          for (var i = 0; i < 9; i++)
            LyricGroup(
              original: LyricLine(
                timeMs: i * 1000,
                text: i.isEven ? '短句' : '用于检查多行文字边界和间距的测试内容',
              ),
              translation: '翻译文本也会在窄窗口内折行',
              endMs: (i + 1) * 1000,
            ),
        ];
        double? initialHeight;
        for (final width in [540.0, 230.0, 130.0, 540.0]) {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: width,
                  height: 500,
                  child: amll
                      ? AmllPhysicsWall(
                          groups: groups,
                          positionMs: 4100,
                          onSeek: (_) {},
                        )
                      : LyricsWall(
                          groups: groups,
                          positionMs: 4100,
                          onSeek: (_) {},
                        ),
                ),
              ),
            ),
          );
          if (initialHeight == null) await tester.pumpAndSettle();
          final dynamic state = tester.state(
            find.byType(amll ? AmllPhysicsWall : LyricsWall),
          );
          final y = state.debugY() as List<double>;
          final h = state.debugHeights() as List<double>;
          initialHeight ??= h[5];
          expect(y[4], closeTo(250, 0.1));
          if (width == 130) expect(h[5], greaterThan(initialHeight));
          if (width == 540) expect(h[5], initialHeight);
          for (var i = 3; i <= 6; i++) {
            final gap = y[i] - y[i - 1] - (h[i] + h[i - 1]) / 2;
            expect(gap, closeTo(18, 0.01), reason: 'width=$width pair=$i');
          }
        }
      });
    }
    testWidgets('rigid wall scroll: any line spacing equals the geometric spacing', (tester) async {
      final groups = buildGroups(30);
      await tester.pumpWidget(buildWall(groups, 10000));
      await settle(tester, frames: 180);
      final state = tester.state<LyricsWallState>(find.byType(LyricsWall));
      expect(state.debugActive(), 10);
      expect(state.debugAnchor(), 10);
      final y = state.debugY();
      final c = state.debugCenters();
      for (var i = 1; i < y.length; i++) {
        expect(y[i] - y[i - 1], closeTo(c[i] - c[i - 1], 0.05));
      }
      final target = 500 * 0.5 - c[10];
      expect(state.debugOffset(), closeTo(target, 1.5));
      // painter 必须读同一个滚动偏移，否则换行后整墙按旧偏移绘制（空白）。
      expect(state.debugFrameOffset(), closeTo(state.debugOffset(), 1e-6));
    });

    testWidgets('a focused line wraps before its active scale can clip at the viewport edge', (tester) async {
      const text = "When you hold me when I'm crashing hard";
      const fontSize = 16.0;
      final intrinsic = measureTextWidth(text, fontSize: fontSize);
      // 让原始内容宽度仅比整行文本宽 1%：未预留缩放宽度时激活行会被视口裁切。
      final viewWidth = (intrinsic * 1.01 + kWallContentInset).ceilToDouble();
      final viewHeight = (fontSize * 8).ceilToDouble();
      tester.view.physicalSize = Size(viewWidth, viewHeight);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final key = GlobalKey();
      final group = LyricGroup(
        original: const LyricLine(timeMs: 0, text: text),
        endMs: 5000,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: key,
            child: Container(
              color: const Color(0xFF000000),
              child: SizedBox(
                width: viewWidth,
                height: viewHeight,
                child: LyricsWall(
                  groups: [group],
                  positionMs: 100,
                  onSeek: (_) {},
                  fontSize: fontSize,
                  playedColor: const Color(0xFFFFFFFF),
                  unplayedColor: const Color(0xFFFFFFFF),
                  showTranslation: false,
                  wordSweep: false,
                  blurQuality: WallBlurQuality.off,
                  enableScale: true,
                ),
              ),
            ),
          ),
        ),
      );
      await settle(tester);
      final state = tester.state<LyricsWallState>(find.byType(LyricsWall));
      final singleLineHeight = fontSize * kLyricLineHeightEm;
      expect(
        state.debugHeights()[0],
        greaterThan(singleLineHeight),
        reason: 'the line should wrap after reserving the focus scale',
      );
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      late List<int> bounds;
      late int imageWidth;
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        final raw = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        final bytes = raw!.buffer.asUint8List();
        var minX = image.width;
        var maxX = -1;
        for (var y = 0; y < image.height; y++) {
          for (var x = 0; x < image.width; x++) {
            final i = (y * image.width + x) * 4;
            if (bytes[i] == 0 && bytes[i + 1] == 0 && bytes[i + 2] == 0) {
              continue;
            }
            if (x < minX) minX = x;
            if (x > maxX) maxX = x;
          }
        }
        bounds = [minX, maxX];
        imageWidth = image.width;
        image.dispose();
      });
      // 预留缩放后，缩放后的行宽最多等于内容区宽度；居中时左右至少各留
      // 半个内容区留白。裁切会让墨迹顶到视口边缘。
      final minMargin = (kWallContentInset / 2).floor() - 1;
      expect(
        bounds[0],
        greaterThanOrEqualTo(minMargin),
        reason: 'ink clipped at the left edge: $bounds',
      );
      expect(
        bounds[1],
        lessThanOrEqualTo(imageWidth - 1 - minMargin),
        reason: 'ink clipped at the right edge: $bounds',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('lyrics remain after a line wrap (the painter uses the live scroll offset)', (tester) async {
      final key = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 500,
              child: RepaintBoundary(
                key: key,
                child: LyricsWall(
                  groups: buildGroups(30),
                  positionMs: 29000,
                  blurQuality: WallBlurQuality.off,
                  onSeek: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await settle(tester);
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await tester.runAsync(boundary.toImage);
      if (image == null) fail('screenshot failed');
      final data = await tester.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      image.dispose();
      if (data == null) fail('pixel read failed');
      final bytes = data.buffer.asUint8List();
      var painted = 0;
      for (var i = 3; i < bytes.length; i += 4) {
        if (bytes[i] > 8) painted++;
      }
      expect(painted, greaterThan(0), reason: 'lyrics should not go fully blank after a line wrap');
    });

    testWidgets('the anchor / highlight lands on the new line right after seek', (tester) async {
      final groups = buildGroups(30);
      await tester.pumpWidget(buildWall(groups, 1000));
      await settle(tester, frames: 30);
      await tester.pumpWidget(buildWall(groups, 25000));
      await tester.pump(const Duration(milliseconds: 16));
      final state = tester.state<LyricsWallState>(find.byType(LyricsWall));
      expect(state.debugActive(), 25);
      expect(state.debugAnchor(), 25);
      await settle(tester);
      final c = state.debugCenters();
      expect(state.debugOffset(), closeTo(250 - c[25], 1.5));
    });

    testWidgets('normal advance keeps the wall in sync and spacing returns to the geometric value after settling', (tester) async {
      final groups = buildGroups(20, stepMs: 400, durationMs: 400);
      var pos = 200;
      Widget wall() => buildWall(groups, pos, playing: true);
      await tester.pumpWidget(wall());
      await settle(tester, frames: 60);

      // 跨过一行：中段所有行保持同一滚动偏移。
      pos = 600;
      await tester.pumpWidget(wall());
      await tester.pump(const Duration(milliseconds: 16));
      var state = tester.state<LyricsWallState>(find.byType(LyricsWall));
      final mid = state.debugY();
      final c = state.debugCenters();
      var differential = false;
      for (var k = 1; k < math.min(mid.length, 12); k++) {
        if ((mid[k] - mid[k - 1] - (c[k] - c[k - 1])).abs() > 0.05) {
          differential = true;
          break;
        }
      }
      expect(differential, isFalse, reason: 'mid-wrap should translate the whole wall instead of squeezing lines');

      await settle(tester, frames: 90);
      state = tester.state<LyricsWallState>(find.byType(LyricsWall));
      final y = state.debugY();
      final c2 = state.debugCenters();
      for (var k = 1; k < math.min(y.length, 12); k++) {
        expect(y[k] - y[k - 1], closeTo(c2[k] - c2[k - 1], 1.5));
      }
    });

    testWidgets('spacing never collapses into overlap on multi-line wraps', (tester) async {
      const long =
          '这是一个很长很长的歌词行用来验证换行之后在多行高度下滚动时'
          '相邻歌词不会因为级联挤压而互相叠在一起再补充一点内容';
      final groups = [
        for (var i = 0; i < 30; i++)
          LyricGroup(
            original: LyricLine(timeMs: i * 500, text: long),
            endMs: i * 500 + 480,
          ),
      ];
      var pos = 0;
      await tester.pumpWidget(buildWall(groups, pos, playing: true));
      // 先让飞入动画收敛，避免入口几帧的窗口外停驻影响断言。
      await settle(tester, frames: 120);
      for (var f = 0; f < 240; f++) {
        pos += 16;
        await tester.pumpWidget(buildWall(groups, pos, playing: true));
        await tester.pump(const Duration(milliseconds: 16));
        final state = tester.state<LyricsWallState>(find.byType(LyricsWall));
        final y = state.debugY();
        final h = state.debugHeights();
        for (var i = 1; i < math.min(y.length, 20); i++) {
          // 只断言两行都至少部分在视口内的情况。
          final bot0 = y[i - 1] + h[i - 1] / 2;
          final top1 = y[i] - h[i] / 2;
          if (bot0 <= 4 || top1 >= 496) continue;
          final visual = y[i] - y[i - 1] - (h[i] + h[i - 1]) / 2;
          expect(
            visual,
            closeTo(18, 0.01),
            reason: 'net spacing changed for frame=$f pair=$i ($visual)',
          );
        }
      }
    });

    testWidgets('panel blur intensity eases to zero on hover', (tester) async {
      await tester.pumpWidget(buildWall(buildGroups(20), 5000));
      await settle(tester);
      final state = tester.state<LyricsWallState>(find.byType(LyricsWall));
      expect(state.debugPanelBlur(), greaterThan(0.9));

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: Offset.zero);
      addTearDown(gesture.removePointer);
      await gesture.moveTo(tester.getCenter(find.byType(LyricsWall)));
      await settle(tester, frames: 45);
      expect(state.debugPanelBlur(), lessThan(0.1));
    });

    testWidgets('the auto tier disables blur after consecutive dropped frames', (tester) async {
      await tester.pumpWidget(buildWall(buildGroups(20), 5000, playing: true));
      await tester.pump(const Duration(milliseconds: 16));
      final state = tester.state<LyricsWallState>(find.byType(LyricsWall));
      expect(state.debugBlurMode(), WallBlurMode.panel);
      for (var i = 0; i < 48; i++) {
        state.debugNoteFrame(rasterMs: 20, uiMs: 3);
      }
      await tester.pump(const Duration(milliseconds: 16));
      expect(state.debugBlurDegraded(), isTrue);
      expect(state.debugBlurMode(), WallBlurMode.off);
    });

    testWidgets('drag browsing keeps the offset bounded and preserves line spacing', (tester) async {
      await tester.pumpWidget(buildWall(buildGroups(30), 10000));
      await settle(tester);
      final state = tester.state<LyricsWallState>(find.byType(LyricsWall));
      final center = tester.getCenter(find.byType(LyricsWall));
      final gesture = await tester.startGesture(center);
      await gesture.moveBy(const Offset(0, -120));
      await tester.pump(const Duration(milliseconds: 16));
      final (min, max) = state.debugUserBounds();
      expect(state.debugUser(), greaterThanOrEqualTo(min));
      expect(state.debugUser(), lessThanOrEqualTo(max));
      expect(state.debugUserScrolling(), isTrue);
      final y = state.debugY();
      final c = state.debugCenters();
      for (var i = 1; i < math.min(y.length, 10); i++) {
        expect(y[i] - y[i - 1], closeTo(c[i] - c[i - 1], 0.05));
      }
      await gesture.up();
    });

    testWidgets('wheel browsing changes the wall offset and keeps browsing mode', (tester) async {
      await tester.pumpWidget(buildWall(buildGroups(30), 10000));
      await settle(tester);
      final state = tester.state<LyricsWallState>(find.byType(LyricsWall));
      final before = state.debugOffset();
      final center = tester.getCenter(find.byType(LyricsWall));
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: center,
          scrollDelta: const Offset(0, 120),
          kind: PointerDeviceKind.mouse,
        ),
      );
      await settle(tester, frames: 45);
      expect(state.debugUserScrolling(), isTrue);
      expect(state.debugUser(), lessThan(0));
      expect(
        state.debugOffset(),
        lessThan(before - 1),
        reason: 'scrolling down should push the wall content up',
      );
    });

    testWidgets('the legacy AMLL entry point still mounts and paints', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 500,
              child: AmllPhysicsWall(
                groups: buildGroups(20),
                positionMs: 5000,
                playing: true,
                onSeek: (_) {},
              ),
            ),
          ),
        ),
      );
      await settle(tester, frames: 30);
      expect(tester.takeException(), isNull);
    });

    testWidgets('syllables / translation / romanization paint in both panel and per-line tiers', (tester) async {
      final groups = [
        const LyricGroup(
          original: LyricLine(timeMs: 0, text: '逐字歌词'),
          endMs: 2000,
          translation: 'translation',
          translationFragments: [
            LyricFragment(text: 'trans', startMs: 0, durationMs: 1000),
            LyricFragment(text: 'lation', startMs: 1000, durationMs: 1000),
          ],
          romaji: 'romaji line',
          romajiFragments: [
            LyricFragment(text: 'romaji', startMs: 0, durationMs: 1000),
            LyricFragment(text: ' line', startMs: 1000, durationMs: 1000),
          ],
          fragments: [
            LyricFragment(text: '逐', startMs: 0, durationMs: 700),
            LyricFragment(text: '字', startMs: 700, durationMs: 700),
            LyricFragment(text: '歌', startMs: 1400, durationMs: 300),
            LyricFragment(text: '词', startMs: 1700, durationMs: 300),
          ],
        ),
        const LyricGroup(
          original: LyricLine(timeMs: 2000, text: '下一行'),
          endMs: 3000,
        ),
      ];
      for (final quality in [
        WallBlurQuality.fast,
        WallBlurQuality.quality,
        WallBlurQuality.lite,
        WallBlurQuality.off,
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 400,
                height: 500,
                child: LyricsWall(
                  groups: groups,
                  positionMs: 900,
                  playing: true,
                  showRomanization: true,
                  blurQuality: quality,
                  onSeek: (_) {},
                ),
              ),
            ),
          ),
        );
        await settle(tester, frames: 20);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('tapping a line seeks to its start', (tester) async {
      int? seeked;
      await tester.pumpWidget(
        buildWall(buildGroups(20), 0, onSeek: (ms) => seeked = ms),
      );
      await settle(tester);
      final rect = tester.getRect(find.byType(LyricsWall));
      await tester.tapAt(Offset(rect.center.dx, rect.top + 40));
      await tester.pump();
      expect(seeked, isNotNull);
    });

    testWidgets('steady frame uses the baked texture path', (tester) async {
      await tester.pumpWidget(buildWall(buildGroups(30), 2500));
      await tester.pumpAndSettle();
      final state = tester.state<LyricsWallState>(find.byType(LyricsWall));
      expect(state.debugStaticIdle(), isTrue);
      expect(state.debugBakeActive(), isTrue);
      expect(state.debugBakedLineCount(), greaterThan(0));
    });

    testWidgets('line-wrap transition falls back to the current path and the texture is restored after settling', (tester) async {
      final groups = buildGroups(30);
      await tester.pumpWidget(buildWall(groups, 2500));
      await tester.pumpAndSettle();
      final state = tester.state<LyricsWallState>(find.byType(LyricsWall));
      expect(state.debugBakeActive(), isTrue);

      // 推进一行（1000ms，不触发 seek 吸附）：弹簧开始滚动。
      await tester.pumpWidget(buildWall(groups, 3500));
      await tester.pump(const Duration(milliseconds: 16));
      expect(state.debugBakeActive(), isFalse);

      await tester.pumpAndSettle();
      expect(state.debugBakeActive(), isTrue);
    });

    testWidgets('hover invalidates the baked texture', (tester) async {
      await tester.pumpWidget(buildWall(buildGroups(20), 5000));
      await tester.pumpAndSettle();
      final state = tester.state<LyricsWallState>(find.byType(LyricsWall));
      expect(state.debugBakeActive(), isTrue);

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: Offset.zero);
      addTearDown(gesture.removePointer);
      await gesture.moveTo(tester.getCenter(find.byType(LyricsWall)));
      await settle(tester, frames: 45);
      expect(state.debugBakeActive(), isFalse);
    });

    testWidgets('the texture path is skipped once baking is turned off', (tester) async {
      await tester.pumpWidget(buildWall(buildGroups(20), 5000));
      await tester.pumpAndSettle();
      final state = tester.state<LyricsWallState>(find.byType(LyricsWall));
      expect(state.debugBakeActive(), isTrue);
      state.debugSetBakeEnabled(false);
      await tester.pumpAndSettle();
      expect(state.debugBakeActive(), isFalse);
    });

    testWidgets('the baked image is released when the widget is disposed without throwing', (tester) async {
      await tester.pumpWidget(buildWall(buildGroups(30), 2500));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}
