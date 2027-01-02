// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 对唱分栏布局回归（对齐 SPlayer-Next 区分方案）：
/// 二元主唱/对唱标记、左右分栏（15% / 窄屏 8% 对侧缩进）、两墙像素验证。
library;

import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/services/lyrics/lyric_line.dart';
import 'package:archoera_mvsync/services/lyrics/lyric_roles.dart';
import 'package:archoera_mvsync/services/lyrics/ttml_parser.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_amll/lyrics_physics_wall.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_shared/lyrics_duet.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_shared/lyrics_mixed.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_wall/lyrics_wall.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_wall/wall_geometry.dart';

LyricGroup line(String text, int atMs, {bool duet = false, bool bg = false}) =>
    LyricGroup(
      original: LyricLine(timeMs: atMs, text: text),
      endMs: atMs + 1000,
      isDuet: duet,
      isBG: bg,
    );

LyricGroup mixedLine() => const LyricGroup(
  original: LyricLine(timeMs: 0, text: '左左右右'),
  endMs: 2000,
  fragments: [
    LyricFragment(
      text: '左左',
      startMs: 0,
      durationMs: 1000,
      vocalSide: LyricVocalSide.left,
    ),
    LyricFragment(
      text: '右右',
      startMs: 1000,
      durationMs: 1000,
      vocalSide: LyricVocalSide.right,
    ),
  ],
);

void main() {
  group('LyricsDuetPlan (multi-agent vocal columns)', () {
    test('not enabled without any duet line, layout keeps the default alignment', () {
      expect(LyricsDuetPlan.fromGroups([]).isActive, isFalse);
      final plan = LyricsDuetPlan.fromGroups([line('a', 0), line('b', 1000)]);
      expect(plan.isActive, isFalse);
      expect(plan.resolve(line('a', 0), TextAlign.center), TextAlign.center);
    });

    test('enabled as soon as a duet line appears: lead on the left, duet on the right, no longer centered', () {
      final plan = LyricsDuetPlan.fromGroups([
        line('主唱', 0),
        line('对唱', 1000, duet: true),
        line('合唱', 2000),
      ]);
      expect(plan.isActive, isTrue);
      expect(plan.resolve(line('主', 0), TextAlign.center), TextAlign.left);
      expect(
        plan.resolve(line('对', 1000, duet: true), TextAlign.center),
        TextAlign.right,
      );
      expect(
        plan.resolve(line('合', 2000), TextAlign.center),
        TextAlign.left,
        reason: 'unison / unmarked lines belong to the lead side',
      );
    });

    test('opposite column inset: 15% normally, 8% on narrow screens (<=600), background rows are not narrowed', () {
      final plan = LyricsDuetPlan.fromGroups([
        line('主', 0),
        line('对', 1000, duet: true),
      ]);
      final main = line('主', 0);
      final duet = line('对', 1000, duet: true);
      final bg = line('和', 1000, duet: true, bg: true);

      // 窄屏 420：maxWidth 396 × 8% ≈ 31.68，分栏宽 364.32。
      expect(plan.lineWidth(main, 396, 420), closeTo(396 * 0.92, 1e-6));
      expect(plan.lineWidth(duet, 396, 420), closeTo(396 * 0.92, 1e-6));
      expect(plan.lineWidth(bg, 396, 420), closeTo(396, 1e-6));

      // 宽屏 800：maxWidth 776 × 15% = 116.4，分栏宽 659.6。
      expect(plan.lineWidth(main, 776, 800), closeTo(776 * 0.85, 1e-6));

      // 水平位置：主声部贴内容区左缘；对唱内容盒贴右缘（缩进在左侧）。
      final narrowW = plan.lineWidth(duet, 396, 420);
      expect(
        plan.lineLeft(
          g: main,
          viewportWidth: 420,
          maxWidth: 396,
          paragraphWidth: narrowW,
        ),
        closeTo(12, 1e-6),
      );
      expect(
        plan.lineLeft(
          g: duet,
          viewportWidth: 420,
          maxWidth: 396,
          paragraphWidth: narrowW,
        ),
        closeTo(12 + 396 - narrowW, 1e-6),
      );
      // 背景行保持整行宽度：左缘仍在内容区左侧（靠右由 textAlign 完成）。
      expect(
        plan.lineLeft(
          g: bg,
          viewportWidth: 420,
          maxWidth: 396,
          paragraphWidth: 396,
        ),
        closeTo(12, 1e-6),
      );
    });

    test('multi-agent: left / right / center tracks, group chorus stays centered and is not narrowed', () {
      final left = line('甲', 0);
      final right = line('乙', 1000, duet: true);
      final center = LyricGroup(
        original: const LyricLine(timeMs: 2000, text: '合唱'),
        endMs: 3000,
        agentId: 'v1000',
        agentType: LyricAgentType.group,
        vocalSide: LyricVocalSide.center,
      );
      final plan = LyricsDuetPlan.fromGroups([left, right, center]);
      expect(plan.isActive, isTrue);
      expect(plan.resolve(left, TextAlign.center), TextAlign.left);
      expect(plan.resolve(right, TextAlign.center), TextAlign.right);
      expect(plan.resolve(center, TextAlign.center), TextAlign.center);
      expect(plan.lineWidth(center, 396, 420), closeTo(396, 1e-6));
      expect(
        plan.lineLeft(
          g: center,
          viewportWidth: 420,
          maxWidth: 396,
          paragraphWidth: 200,
        ),
        closeTo(12 + (396 - 200) / 2, 1e-6),
      );
    });

    test('word-level mixing: a line is split into left and right columns with equal slots, the plan keeps full width and stays centered', () {
      final mixed = LyricGroup(
        original: const LyricLine(timeMs: 0, text: '左 右'),
        endMs: 2000,
        fragments: const [
          LyricFragment(
            text: '左',
            startMs: 0,
            durationMs: 500,
            vocalSide: LyricVocalSide.left,
          ),
          LyricFragment(
            text: ' ',
            startMs: 400,
            durationMs: 100,
            vocalSide: LyricVocalSide.left,
          ),
          LyricFragment(
            text: '右',
            startMs: 500,
            durationMs: 500,
            vocalSide: LyricVocalSide.right,
          ),
        ],
      );
      expect(mixed.hasMixedFragmentSides, isTrue);
      final lanes = splitLyricMixedLanes(mixed)!;
      expect(lanes.map((l) => l.side).toList(), [
        LyricVocalSide.left,
        LyricVocalSide.right,
      ]);
      expect(lanes[0].text, '左');
      expect(lanes[1].text, '右');
      final slots = layoutLyricMixedLanes(lanes, 396);
      expect(slots, hasLength(2));
      expect(slots[0].left, closeTo(0, 1e-9));
      expect(slots[1].left, greaterThan(190));
      expect(slots[0].width, closeTo(slots[1].width, 1e-9));
      expect(slots[0].width + slots[1].width, lessThan(396));

      final plan = LyricsDuetPlan.fromGroups([mixed]);
      expect(plan.isActive, isTrue);
      expect(plan.lineWidth(mixed, 396, 420), closeTo(396, 1e-9));
      expect(plan.resolve(mixed, TextAlign.center), TextAlign.center);

      final offPlan = LyricsDuetPlan.fromGroups([mixed], enableMixed: false);
      expect(offPlan.isActive, isFalse);
      expect(offPlan.mixedEnabled, isFalse);
      expect(offPlan.resolve(mixed, TextAlign.center), TextAlign.center);
    });

    test('WallGeometry measures with the column-narrowed line width', () {
      // 40 个全角字：整行宽 376 时两行，分栏宽 ~346 时三行。
      final longText = '字' * 40;
      final groups = [line(longText, 0), line('对', 1000, duet: true)];
      final plain = WallGeometry(
        groups: [line(longText, 0)],
        style: const WallGeometryStyle(fontSize: 18, maxWidth: 376),
      );
      final duet = WallGeometry(
        groups: groups,
        style: WallGeometryStyle(
          fontSize: 18,
          maxWidth: 376,
          duet: LyricsDuetPlan.fromGroups(groups),
          viewportWidth: 400,
        ),
      );
      plain.measureRange(0, 1);
      duet.measureRange(0, 1);
      expect(
        duet.heights[0],
        greaterThan(plain.heights[0]),
        reason: 'a narrower column should wrap a long line earlier (measured height is larger)',
      );
    });

    test('WallGeometry: word-level mixing measures line height per column width (long columns wrap)', () {
      final short = LyricGroup(
        original: const LyricLine(timeMs: 0, text: '甲乙'),
        fragments: const [
          LyricFragment(
            text: '甲',
            startMs: 0,
            durationMs: 500,
            vocalSide: LyricVocalSide.left,
          ),
          LyricFragment(
            text: '乙',
            startMs: 500,
            durationMs: 500,
            vocalSide: LyricVocalSide.right,
          ),
        ],
      );
      final long = LyricGroup(
        original: LyricLine(timeMs: 0, text: '${'甲' * 20}乙'),
        fragments: [
          LyricFragment(
            text: '甲' * 20,
            startMs: 0,
            durationMs: 500,
            vocalSide: LyricVocalSide.left,
          ),
          const LyricFragment(
            text: '乙',
            startMs: 500,
            durationMs: 500,
            vocalSide: LyricVocalSide.right,
          ),
        ],
      );
      final style = WallGeometryStyle(
        fontSize: 18,
        maxWidth: 396,
        duet: LyricsDuetPlan.fromGroups([short]),
        viewportWidth: 420,
      );
      final shortG = WallGeometry(groups: [short], style: style);
      final longG = WallGeometry(groups: [long], style: style);
      shortG.measureRange(0, 1);
      longG.measureRange(0, 1);
      expect(longG.heights[0], greaterThan(shortG.heights[0]));
    });

    test('scale horizontal anchor: left / right / center', () {
      expect(
        lyricsScaleAnchorX(align: TextAlign.left, width: 500, contentInset: 24),
        closeTo(12, 1e-9),
      );
      expect(
        lyricsScaleAnchorX(
          align: TextAlign.right,
          width: 500,
          contentInset: 24,
        ),
        closeTo(488, 1e-9),
      );
      expect(
        lyricsScaleAnchorX(
          align: TextAlign.center,
          width: 500,
          contentInset: 24,
        ),
        closeTo(250, 1e-9),
      );
    });
  });

  group('speaker markers follow the real TTML vocal side', () {
    String ttml(String ps) =>
        '<tt xmlns="http://www.w3.org/ns/ttml" '
        'xmlns:ttm="http://www.w3.org/ns/ttml#metadata">'
        '<head><metadata>'
        '<ttm:agent type="person" xml:id="v1"/>'
        '<ttm:agent type="other" xml:id="v2"/>'
        '</metadata></head><body><div>$ps</div></body></tt>';

    test('TTML line alignment: marker rows removed, background inherits, platform translation kept', () {
      const content =
          '[00:00.000]<0,100>词<100,100>曲：某人\n'
          '[00:01.000]<0,100>牧<100,100>言<200,100>：\n'
          '[00:02.000]<0,100>主<100,100>唱\n'
          '[00:03.000]<0,100>胖<100,100>虎<200,100>：\n'
          '[00:04.000]<0,100>对<100,100>唱\n'
          '[00:04.500]（和声）\n'
          '[00:05.000]<0,100>又<100,100>一<200,100>句\n'
          '[00:06.000]<0,100>牧<100,100>言<200,100>：\n'
          '[00:07.000]<0,100>回<100,100>到<200,100>主<300,100>唱\n';
      final platform = parseLyricGroups(
        content: content,
        format: 'krc',
        translation:
            '[00:01.000]Mu Yan:\n'
            '[00:02.000]Main\n'
            '[00:03.000]Pang Hu:\n'
            '[00:04.000]Duet line\n'
            '[00:07.000]Back to main\n',
      );
      final roles = parseTtmlLyrics(
        ttml(
          '<p begin="00:00.000" end="00:01.000" ttm:agent="v1">词曲：某人</p>'
          '<p begin="00:02.000" end="00:03.000" ttm:agent="v1">主唱</p>'
          '<p begin="00:04.000" end="00:04.500" ttm:agent="v2">对唱</p>'
          '<p begin="00:04.500" end="00:05.000" ttm:agent="v2">和声</p>'
          '<p begin="00:05.000" end="00:06.000" ttm:agent="v2">又一句</p>'
          '<p begin="00:07.000" end="00:08.000" ttm:agent="v1">回到主唱</p>',
        ),
      );
      final groups = applyDuetRoles(platform, roles);
      expect(
        [for (final g in groups) g.original.text],
        ['词曲：某人', '主唱', '对唱', '和声', '又一句', '回到主唱'],
        reason: 'speaker marker rows never enter the visible lyrics',
      );
      expect(
        [for (final g in groups) g.isDuet],
        [false, false, true, true, true, false],
        reason: 'the vocal side comes from TTML line alignment and background vocals follow the current speaker',
      );
      expect(groups[3].isBG, isTrue);
      expect(groups[1].translation, 'Main');
      expect(groups[2].translation, 'Duet line');
    });

    test('multi-singer chorus is not guessed by name: Jcool/Vai/Liu/Garyu are lead, Ouyang is duet', () {
      const content =
          '[00:10.000]Jcool：\n'
          '[00:11.000]Jcool line\n'
          '[00:12.000]Vai：\n'
          '[00:13.000]Vai line\n'
          '[00:14.000]欧阳：\n'
          '[00:15.000]欧阳 line\n'
          '[00:16.000]留：\n'
          '[00:17.000]留 line\n'
          '[00:18.000]Garyu：\n'
          '[00:19.000]Garyu line\n'
          '[00:20.000]欧阳：\n'
          '[00:21.000]欧阳 again\n';
      final platform = parseLyricGroups(content: content, format: 'lrc');
      // TTML 才记录真实人声轨：v1 覆盖全部男声成员，v2 只有欧阳。
      final roles = parseTtmlLyrics(
        ttml(
          '<p begin="00:11.000" end="00:12.000" ttm:agent="v1">Jcool line</p>'
          '<p begin="00:13.000" end="00:14.000" ttm:agent="v1">Vai line</p>'
          '<p begin="00:15.000" end="00:16.000" ttm:agent="v2">欧阳 line</p>'
          '<p begin="00:17.000" end="00:18.000" ttm:agent="v1">留 line</p>'
          '<p begin="00:19.000" end="00:20.000" ttm:agent="v1">Garyu line</p>'
          '<p begin="00:21.000" end="00:22.000" ttm:agent="v2">欧阳 again</p>',
        ),
      );
      final groups = applyDuetRoles(platform, roles);
      expect(
        [for (final g in groups) g.original.text],
        [
          'Jcool line',
          'Vai line',
          '欧阳 line',
          '留 line',
          'Garyu line',
          '欧阳 again',
        ],
      );
      expect(
        [for (final g in groups) g.isDuet],
        [false, false, true, false, false, true],
        reason: 'members of the same side share it, not every name after the first is a duet',
      );
    });

    test('no TTML: binary fallback only for two speakers, no inference with three or more', () {
      final two = parseLyricGroups(
        content:
            '[00:01.000]牧言：\n'
            '[00:02.000]主唱\n'
            '[00:03.000]胖虎：\n'
            '[00:04.000]对唱\n',
        format: 'lrc',
      );
      final twoOut = applyDuetRoles(two, const []);
      expect([for (final g in twoOut) g.original.text], ['主唱', '对唱']);
      expect([for (final g in twoOut) g.isDuet], [false, true]);

      final three = parseLyricGroups(
        content:
            '[00:01.000]甲：\n'
            '[00:02.000]一\n'
            '[00:03.000]乙：\n'
            '[00:04.000]二\n'
            '[00:05.000]丙：\n'
            '[00:06.000]三\n',
        format: 'lrc',
      );
      final threeOut = applyDuetRoles(three, const []);
      expect([for (final g in threeOut) g.original.text], ['一', '二', '三']);
      expect(
        threeOut.every((g) => !g.isDuet),
        isTrue,
        reason: 'no name inference with three or more singers and no TTML vocal side',
      );
    });

    test('multi-agent alignment keeps agentId / agentType and the center track', () {
      const content =
          '[00:01.000]甲：\n'
          '[00:02.000]甲句\n'
          '[00:03.000]乙：\n'
          '[00:04.000]乙句\n'
          '[00:05.000]丙：\n'
          '[00:06.000]丙句\n'
          '[00:07.000]合唱：\n'
          '[00:08.000]合唱句\n';
      final platform = parseLyricGroups(content: content, format: 'lrc');
      const rolesTtml =
          '<tt xmlns="http://www.w3.org/ns/ttml" '
          'xmlns:ttm="http://www.w3.org/ns/ttml#metadata">'
          '<head><metadata>'
          '<ttm:agent type="person" xml:id="v1"/>'
          '<ttm:agent type="person" xml:id="v2"/>'
          '<ttm:agent type="person" xml:id="v3"/>'
          '<ttm:agent type="group" xml:id="v1000"/>'
          '</metadata></head><body><div>'
          '<p begin="00:02.000" end="00:03.000" ttm:agent="v1">甲句</p>'
          '<p begin="00:04.000" end="00:05.000" ttm:agent="v2">乙句</p>'
          '<p begin="00:06.000" end="00:07.000" ttm:agent="v3">丙句</p>'
          '<p begin="00:08.000" end="00:09.000" ttm:agent="v1000">合唱句</p>'
          '</div></body></tt>';
      final roles = parseTtmlLyrics(rolesTtml);
      final groups = applyDuetRoles(platform, roles);
      expect(
        [for (final g in groups) g.original.text],
        ['甲句', '乙句', '丙句', '合唱句'],
      );
      expect(
        [for (final g in groups) g.vocalSide],
        [
          LyricVocalSide.left,
          LyricVocalSide.right,
          LyricVocalSide.left,
          LyricVocalSide.center,
        ],
      );
      expect([for (final g in groups) g.agentId], ['v1', 'v2', 'v3', 'v1000']);
      expect(
        [for (final g in groups) g.agentType],
        [
          LyricAgentType.person,
          LyricAgentType.person,
          LyricAgentType.person,
          LyricAgentType.group,
        ],
      );
    });

    test('a single speaker / a single marker is left untouched', () {
      final one = parseLyricGroups(
        content: '[00:01.000]牧言：\n[00:02.000]只有主唱\n',
        format: 'lrc',
      );
      expect(hasSpeakerMarkers(one), isFalse);
      expect(applyDuetRoles(one, const []), same(one));
    });
  });

  group('both walls render duet lines in left and right columns', () {
    const boundaryKey = ValueKey('duet-boundary');
    const bg = Color(0xFF101018);
    final groups = [line('AAAA', 0), line('BBBB', 1000, duet: true)];

    /// 截取画面并返回 [top, bottom] 两条行带内墨迹的 x 范围。
    Future<List<(int min, int max)>> captureInk(
      WidgetTester tester,
      List<double> centers,
    ) async {
      final boundary =
          tester.renderObject(find.byKey(boundaryKey)) as RenderRepaintBoundary;
      late List<(int, int)> bounds;
      await tester.runAsync(() async {
        final img = await boundary.toImage(pixelRatio: 1);
        final raw = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
        final b = raw!.buffer.asUint8List();
        bool ink(int x, int y) {
          final i = (y * img.width + x) * 4;
          return b[i] > 60 || b[i + 1] > 60 || b[i + 2] > 70;
        }

        bounds = [
          for (final cy in centers)
            () {
              var minX = img.width;
              var maxX = -1;
              final y0 = (cy - 16).round().clamp(0, img.height - 1);
              final y1 = (cy + 16).round().clamp(0, img.height - 1);
              for (var y = y0; y <= y1; y++) {
                for (var x = 0; x < img.width; x++) {
                  if (!ink(x, y)) continue;
                  if (x < minX) minX = x;
                  if (x > maxX) maxX = x;
                }
              }
              return (minX, maxX);
            }(),
        ];
      });
      return bounds;
    }

    testWidgets('AMLL wall: lead on the left, duet on the right', (tester) async {
      tester.view.physicalSize = const Size(420, 220);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: boundaryKey,
            child: Container(
              color: bg,
              child: SizedBox(
                width: 420,
                height: 220,
                child: AmllPhysicsWall(
                  groups: groups,
                  positionMs: 100,
                  onSeek: (_) {},
                  fontSize: 28,
                  playedColor: const Color(0xFFFFFFFF),
                  unplayedColor: const Color(0xFFFFFFFF),
                  showTranslation: false,
                  blurQuality: LyricsBlurQuality.off,
                  enableScale: false,
                ),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 90; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      // 首行激活中心 = 0.5×220，次行相距「半高 + 行距 + 半高」。
      final h = 28 * 1.2;
      final centers = [110.0, 110 + h + 28];
      final ink = await captureInk(tester, centers);
      expect(ink[0].$1, greaterThanOrEqualTo(0));
      expect(ink[0].$2, lessThan(200), reason: 'lead should sit on the left (${ink[0]})');
      expect(ink[1].$1, greaterThan(220), reason: 'duet should sit on the right (${ink[1]})');
      expect(tester.takeException(), isNull);
    });

    testWidgets('new lyrics wall: lead on the left, duet on the right', (tester) async {
      tester.view.physicalSize = const Size(420, 220);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: boundaryKey,
            child: Container(
              color: bg,
              child: SizedBox(
                width: 420,
                height: 220,
                child: LyricsWall(
                  groups: groups,
                  positionMs: 100,
                  onSeek: (_) {},
                  fontSize: 28,
                  playedColor: const Color(0xFFFFFFFF),
                  unplayedColor: const Color(0xFFFFFFFF),
                  showTranslation: false,
                  blurQuality: WallBlurQuality.off,
                  enableScale: false,
                ),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 90; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final state = tester.state<LyricsWallState>(find.byType(LyricsWall));
      final y = state.debugY();
      expect(y.length, 2);
      final ink = await captureInk(tester, [y[0], y[1]]);
      expect(ink[0].$1, greaterThanOrEqualTo(0));
      expect(ink[0].$2, lessThan(200), reason: 'lead should sit on the left (${ink[0]})');
      expect(ink[1].$1, greaterThan(220), reason: 'duet should sit on the right (${ink[1]})');
      expect(tester.takeException(), isNull);
    });

    testWidgets('AMLL wall: word-level mixing puts left and right side by side in one line', (tester) async {
      tester.view.physicalSize = const Size(420, 220);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: boundaryKey,
            child: Container(
              color: bg,
              child: SizedBox(
                width: 420,
                height: 220,
                child: AmllPhysicsWall(
                  groups: [mixedLine()],
                  positionMs: 100,
                  onSeek: (_) {},
                  fontSize: 28,
                  playedColor: const Color(0xFFFFFFFF),
                  unplayedColor: const Color(0xFFFFFFFF),
                  showTranslation: false,
                  blurQuality: LyricsBlurQuality.off,
                  enableScale: false,
                ),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 90; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final ink = await captureInk(tester, [110.0]);
      expect(ink[0].$1, lessThan(120), reason: 'left column should hug the left (${ink[0]})');
      expect(ink[0].$2, greaterThan(300), reason: 'right column should hug the right (${ink[0]})');
      expect(tester.takeException(), isNull);
    });

    testWidgets('new lyrics wall: word-level mixing puts left and right side by side in one line', (tester) async {
      tester.view.physicalSize = const Size(420, 220);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: boundaryKey,
            child: Container(
              color: bg,
              child: SizedBox(
                width: 420,
                height: 220,
                child: LyricsWall(
                  groups: [mixedLine()],
                  positionMs: 100,
                  onSeek: (_) {},
                  fontSize: 28,
                  playedColor: const Color(0xFFFFFFFF),
                  unplayedColor: const Color(0xFFFFFFFF),
                  showTranslation: false,
                  blurQuality: WallBlurQuality.off,
                  enableScale: false,
                ),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 90; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final state = tester.state<LyricsWallState>(find.byType(LyricsWall));
      final y = state.debugY();
      expect(y.length, 1);
      final ink = await captureInk(tester, [y[0]]);
      expect(ink[0].$1, lessThan(120), reason: 'left column should hug the left (${ink[0]})');
      expect(ink[0].$2, greaterThan(300), reason: 'right column should hug the right (${ink[0]})');
      expect(tester.takeException(), isNull);
    });

    testWidgets('AMLL wall: falls back to a centered full line when word-level mixing is off', (tester) async {
      tester.view.physicalSize = const Size(420, 220);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: boundaryKey,
            child: Container(
              color: bg,
              child: SizedBox(
                width: 420,
                height: 220,
                child: AmllPhysicsWall(
                  groups: [mixedLine()],
                  positionMs: 100,
                  onSeek: (_) {},
                  fontSize: 28,
                  playedColor: const Color(0xFFFFFFFF),
                  unplayedColor: const Color(0xFFFFFFFF),
                  showTranslation: false,
                  blurQuality: LyricsBlurQuality.off,
                  enableScale: false,
                  duetMix: false,
                ),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 90; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final ink = await captureInk(tester, [110.0]);
      expect(ink[0].$1, greaterThan(120), reason: 'the whole line should be centered (${ink[0]})');
      expect(ink[0].$2, lessThan(300), reason: 'should not split into left and right columns (${ink[0]})');
      expect(tester.takeException(), isNull);
    });

    testWidgets('new lyrics wall: falls back to a centered full line when word-level mixing is off', (tester) async {
      tester.view.physicalSize = const Size(420, 220);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: boundaryKey,
            child: Container(
              color: bg,
              child: SizedBox(
                width: 420,
                height: 220,
                child: LyricsWall(
                  groups: [mixedLine()],
                  positionMs: 100,
                  onSeek: (_) {},
                  fontSize: 28,
                  playedColor: const Color(0xFFFFFFFF),
                  unplayedColor: const Color(0xFFFFFFFF),
                  showTranslation: false,
                  blurQuality: WallBlurQuality.off,
                  enableScale: false,
                  duetMix: false,
                ),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 90; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final state = tester.state<LyricsWallState>(find.byType(LyricsWall));
      final y = state.debugY();
      final ink = await captureInk(tester, [y[0]]);
      expect(ink[0].$1, greaterThan(120), reason: 'the whole line should be centered (${ink[0]})');
      expect(ink[0].$2, lessThan(300), reason: 'should not split into left and right columns (${ink[0]})');
      expect(tester.takeException(), isNull);
    });
  });
}
