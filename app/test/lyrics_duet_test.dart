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
  group('LyricsDuetPlan（多 agent 声部分栏）', () {
    test('没有任何对唱行时不启用，保持布局默认对齐', () {
      expect(LyricsDuetPlan.fromGroups([]).isActive, isFalse);
      final plan = LyricsDuetPlan.fromGroups([line('a', 0), line('b', 1000)]);
      expect(plan.isActive, isFalse);
      expect(plan.resolve(line('a', 0), TextAlign.center), TextAlign.center);
    });

    test('出现对唱行即启用：主声部靠左、对唱靠右，不再居中', () {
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
        reason: '齐唱/无标记归入主声部一侧',
      );
    });

    test('分栏对侧缩进：常规 15%，窄屏（≤600）8%，背景行不减宽', () {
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

    test('多 agent：左侧 / 右侧 / 居中三轨，group 合唱居中且不减宽', () {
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

    test('词级混排：单行按左右列分组，槽位等分，plan 保持整行宽且居中', () {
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

    test('WallGeometry 实测使用分栏后的行宽', () {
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
        reason: '分栏缩窄后长行应更早换行（实测行高更大）',
      );
    });

    test('WallGeometry：词级混排按列宽测量行高（长列会换行）', () {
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

    test('缩放水平锚点：左 / 右 / 居中', () {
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

  group('说话人标记按 TTML 真实声部归属', () {
    String ttml(String ps) =>
        '<tt xmlns="http://www.w3.org/ns/ttml" '
        'xmlns:ttm="http://www.w3.org/ns/ttml#metadata">'
        '<head><metadata>'
        '<ttm:agent type="person" xml:id="v1"/>'
        '<ttm:agent type="other" xml:id="v2"/>'
        '</metadata></head><body><div>$ps</div></body></tt>';

    test('TTML 行对齐：标记行移除、背景继承、平台翻译保留', () {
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
        reason: '说话人标记行不进入可见歌词',
      );
      expect(
        [for (final g in groups) g.isDuet],
        [false, false, true, true, true, false],
        reason: '声部由 TTML 行对齐获得，背景人声跟随当前说话人',
      );
      expect(groups[3].isBG, isTrue);
      expect(groups[1].translation, 'Main');
      expect(groups[2].translation, 'Duet line');
    });

    test('多人合唱不按名字猜：Jcool/Vai/留/Garyu 同为主声部，欧阳为对唱', () {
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
        reason: '同一声部成员共享一侧，不能把除首名外的所有名字都判成对唱',
      );
    });

    test('无 TTML：仅两名说话人做二元兜底；三人以上不推断', () {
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
        reason: '三人以上且无 TTML 声部时不做名字推断',
      );
    });

    test('多 agent 声部对齐保留 agentId / agentType 与居中轨道', () {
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

    test('只有一种说话人 / 单个标记不处理', () {
      final one = parseLyricGroups(
        content: '[00:01.000]牧言：\n[00:02.000]只有主唱\n',
        format: 'lrc',
      );
      expect(hasSpeakerMarkers(one), isFalse);
      expect(applyDuetRoles(one, const []), same(one));
    });
  });

  group('两个墙体渲染对唱左右分栏', () {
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

    testWidgets('AMLL 墙：主唱靠左、对唱靠右', (tester) async {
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
      expect(ink[0].$2, lessThan(200), reason: '主唱应靠左 (${ink[0]})');
      expect(ink[1].$1, greaterThan(220), reason: '对唱应靠右 (${ink[1]})');
      expect(tester.takeException(), isNull);
    });

    testWidgets('新歌词墙：主唱靠左、对唱靠右', (tester) async {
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
      expect(ink[0].$2, lessThan(200), reason: '主唱应靠左 (${ink[0]})');
      expect(ink[1].$1, greaterThan(220), reason: '对唱应靠右 (${ink[1]})');
      expect(tester.takeException(), isNull);
    });

    testWidgets('AMLL 墙：词级混排单行内左右并排', (tester) async {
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
      expect(ink[0].$1, lessThan(120), reason: '左列应贴左 (${ink[0]})');
      expect(ink[0].$2, greaterThan(300), reason: '右列应贴右 (${ink[0]})');
      expect(tester.takeException(), isNull);
    });

    testWidgets('新歌词墙：词级混排单行内左右并排', (tester) async {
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
      expect(ink[0].$1, lessThan(120), reason: '左列应贴左 (${ink[0]})');
      expect(ink[0].$2, greaterThan(300), reason: '右列应贴右 (${ink[0]})');
      expect(tester.takeException(), isNull);
    });

    testWidgets('AMLL 墙：关闭词级混排后回落为整行居中', (tester) async {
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
      expect(ink[0].$1, greaterThan(120), reason: '整行应居中 (${ink[0]})');
      expect(ink[0].$2, lessThan(300), reason: '不应左右分列 (${ink[0]})');
      expect(tester.takeException(), isNull);
    });

    testWidgets('新歌词墙：关闭词级混排后回落为整行居中', (tester) async {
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
      expect(ink[0].$1, greaterThan(120), reason: '整行应居中 (${ink[0]})');
      expect(ink[0].$2, lessThan(300), reason: '不应左右分列 (${ink[0]})');
      expect(tester.takeException(), isNull);
    });
  });
}
