// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 歌词 AMLL 引擎「AMLL 对齐」新增能力的回归测试：
/// 播放时钟插值、逐字渲染几何、间奏识别、背景人声行、景深（缩放/失焦）。
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show PointerDeviceKind;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/services/lyrics/engine/lyric_pipeline.dart';
import 'package:archoera_mvsync/services/lyrics/lyric_line.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_amll/curves.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_shared/lyrics_interludes.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_shared/lyrics_clock.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_shared/lyrics_fragment_render.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_shared/lyrics_layout.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_amll/lyrics_physics_wall.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_amll/lyrics_word_anim.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_amll/spring_policy.dart';

List<LyricGroup> buildGroups(int count) => [
  for (var i = 0; i < count; i++)
    LyricGroup(
      original: LyricLine(timeMs: i * 1000, text: '第 $i 行'),
      endMs: (i + 1) * 1000,
    ),
];

Widget buildWall(
  List<LyricGroup> groups,
  int pos, {
  bool playing = false,
  bool showRomanization = false,
  bool showTranslation = true,
  LyricsBlurQuality blurQuality = LyricsBlurQuality.auto,
  double width = 400,
  double height = 500,
}) => MaterialApp(
  home: Scaffold(
    body: SizedBox(
      width: width,
      height: height,
      child: AmllPhysicsWall(
        groups: groups,
        positionMs: pos,
        playing: playing,
        showRomanization: showRomanization,
        showTranslation: showTranslation,
        blurQuality: blurQuality,
        onSeek: (_) {},
      ),
    ),
  ),
);

dynamic stateOf(WidgetTester tester) =>
    tester.state(find.byType(AmllPhysicsWall));

Future<void> settle(WidgetTester tester, {int frames = 90}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void main() {
  group('LyricsClock', () {
    test('non-playing state equals the anchor position exactly', () {
      final c = LyricsClock()..reset(1000, playing: false);
      c.tick(0.5);
      expect(c.valueMs, 1000);
      expect(c.isRunning, isFalse);
    });

    test('playing state extrapolates per tick and is clamped to the cap', () {
      final c = LyricsClock()..reset(1000, playing: true);
      c.tick(0.05);
      expect(c.valueMs, 1050);
      // 一次超大 tick 最多外推 kLyricsClockMaxExtrapolateMs。
      c.tick(5.0);
      expect(c.valueMs, 1000 + kLyricsClockMaxExtrapolateMs);
    });

    test('anchor position change resets the extrapolation', () {
      final c = LyricsClock()..reset(1000, playing: true);
      c.tick(0.1);
      expect(c.valueMs, greaterThan(1000));
      c.anchor(2000, playing: true);
      expect(c.valueMs, 2000);
    });

    test('repeated reports at the same position keep the extrapolation (stops at the cap when events stall)', () {
      final c = LyricsClock()..reset(1000, playing: true);
      c.tick(0.1);
      final v = c.valueMs;
      c.anchor(1000, playing: true);
      expect(c.valueMs, v);
    });

    test('playback state change resets the extrapolation', () {
      final c = LyricsClock()..reset(1000, playing: true);
      c.tick(0.1);
      expect(c.valueMs, greaterThan(1000));
      c.anchor(1000, playing: false);
      expect(c.valueMs, 1000);
      expect(c.isRunning, isFalse);
    });
  });

  group('easing curves', () {
    test('cubicBezier endpoints and monotonicity', () {
      expect(cubicBezier(0, 0.2, 0.4, 0.58, 1), 0);
      expect(cubicBezier(1, 0.2, 0.4, 0.58, 1), 1);
      var last = -1.0;
      for (var i = 0; i <= 20; i++) {
        final v = cubicBezier(i / 20, 0.2, 0.4, 0.58, 1);
        expect(v, greaterThanOrEqualTo(last));
        last = v;
      }
    });

    test('empathEasing is a 0->1->0 pulse (peak at the midpoint)', () {
      expect(empathEasing(0), 0);
      expect(empathEasing(1), closeTo(0, 1e-9));
      expect(empathEasing(0.5), closeTo(1, 1e-6));
      // 前半段单调升、后半段单调降。
      var last = -1.0;
      for (var i = 0; i <= 10; i++) {
        final v = empathEasing(i / 20);
        expect(v, greaterThanOrEqualTo(last - 1e-9));
        last = v;
      }
      last = 2.0;
      for (var i = 10; i <= 20; i++) {
        final v = empathEasing(i / 20);
        expect(v, lessThanOrEqualTo(last + 1e-9));
        last = v;
      }
    });
  });

  group('per-word animation', () {
    test('short syllables only float up without glow', () {
      final a = resolveWordAnim(
        text: 'a',
        index: 0,
        count: 1,
        relStartMs: 0,
        durationMs: 300,
        lineRelMs: 300,
        fontSize: 20,
      );
      expect(a.glowAlpha, 0);
      expect(a.scale, 1.0);
      // 上浮 0.05em × 20px × easeOut(0.3) ≈ 0.66px。
      expect(a.dy, lessThan(0));
      expect(a.dy, greaterThan(-1.0));
    });

    test('a long CJK syllable triggers a glow pulse (peak at midpoint, zero at both ends)', () {
      WordAnim at(int ms) => resolveWordAnim(
        text: '字',
        index: 0,
        count: 1,
        relStartMs: 0,
        durationMs: 1500,
        lineRelMs: ms,
        fontSize: 20,
      );
      expect(at(0).glowAlpha, closeTo(0, 1e-6));
      final mid = at(900); // du=1800（末词 ×1.2）→ 峰值
      expect(mid.glowAlpha, greaterThan(0));
      expect(mid.glowBlur, greaterThan(0));
      expect(mid.scale, greaterThan(1.0));
    });

    test('latin words use a length threshold (2-7 triggers, too long does not)', () {
      WordAnim anim(String text) => resolveWordAnim(
        text: text,
        index: 0,
        count: 1,
        relStartMs: 0,
        durationMs: 1500,
        lineRelMs: 750,
        fontSize: 20,
      );
      expect(anim('hello').glowAlpha, greaterThan(0));
      expect(anim('a').glowAlpha, 0); // 单字符不触发
      expect(anim('abcdefghij').glowAlpha, 0); // >7 字符不触发
    });

    test('the last word is emphasized more', () {
      final first = resolveWordAnim(
        text: '字',
        index: 0,
        count: 2,
        relStartMs: 0,
        durationMs: 1500,
        lineRelMs: 750,
        fontSize: 20,
      );
      final last = resolveWordAnim(
        text: '字',
        index: 1,
        count: 2,
        relStartMs: 0,
        durationMs: 1500,
        lineRelMs: 900,
        fontSize: 20,
      );
      expect(last.glowAlpha, greaterThan(first.glowAlpha));
      expect(last.scale, greaterThan(first.scale));
    });

    test('background vocals float up twice as far', () {
      WordAnim anim({required bool bg}) => resolveWordAnim(
        text: 'a',
        index: 0,
        count: 1,
        relStartMs: 0,
        durationMs: 400,
        lineRelMs: 400,
        fontSize: 20,
        isBG: bg,
      );
      expect(anim(bg: true).dy, closeTo(anim(bg: false).dy * 2, 1e-9));
    });

    test('no lift before start (negative relative time)', () {
      final a = resolveWordAnim(
        text: 'a',
        index: 0,
        count: 1,
        relStartMs: 1000,
        durationMs: 500,
        lineRelMs: 0,
        fontSize: 20,
      );
      expect(a.dy, 0);
      expect(a.glowAlpha, 0);
    });
  });

  group('interlude detection', () {
    test('a gap >= 7s between the real end of a syllable line and the next line -> interlude', () {
      final groups = [
        LyricGroup(
          original: const LyricLine(timeMs: 0, text: '第一句'),
          endMs: 2000,
          fragments: const [
            LyricFragment(text: '第', startMs: 0, durationMs: 500),
            LyricFragment(text: '一', startMs: 500, durationMs: 500),
            LyricFragment(text: '句', startMs: 1000, durationMs: 500),
          ],
        ),
        LyricGroup(original: const LyricLine(timeMs: 12000, text: '第二句')),
      ];
      final it = computeLyricsInterludes(groups);
      expect(it, hasLength(1));
      expect(it.single.startMs, 2000);
      expect(it.single.endMs, 12000);
      expect(it.single.anchorIndex, 0);
    });

    test('plain LRC (endMs equals the next line start) produces no interlude (matches AMLL)', () {
      final groups = buildGroups(3);
      expect(computeLyricsInterludes(groups), isEmpty);
    });

    test('no interlude when the gap is under 7s', () {
      final groups = [
        LyricGroup(
          original: const LyricLine(timeMs: 0, text: 'A'),
          endMs: 1000,
          fragments: const [
            LyricFragment(text: 'A', startMs: 0, durationMs: 500),
          ],
        ),
        LyricGroup(original: const LyricLine(timeMs: 6000, text: 'B')),
      ];
      expect(computeLyricsInterludes(groups), isEmpty);
    });
  });

  group('background vocal line parsing', () {
    test('a fully parenthesized line -> isBG with the parentheses stripped', () {
      final groups = parseLyricGroups(
        content: '[00:00.000]主句\n[00:02.000]（和声句）\n',
        format: 'lrc',
      );
      expect(groups, hasLength(2));
      expect(groups[0].isBG, isFalse);
      expect(groups[0].original.text, '主句');
      expect(groups[1].isBG, isTrue);
      expect(groups[1].original.text, '和声句');
      // 背景人声行不挂翻译。
      expect(groups[1].translation, isNull);
    });

    test('half-width parentheses are recognized too', () {
      final groups = parseLyricGroups(
        content: '[00:00.000](backing)\n',
        format: 'lrc',
      );
      expect(groups.single.isBG, isTrue);
      expect(groups.single.original.text, 'backing');
    });

    test('syllable lines strip the parentheses and keep segment timing', () {
      final groups = parseLyricGroups(
        content: '[00:00.000]<0,200>（<200,300>和<500,300>声<800,200>）\n',
        format: 'yrc',
      );
      expect(groups.single.isBG, isTrue);
      expect(groups.single.original.text, '和声');
      final frags = groups.single.fragments!;
      expect(frags.map((f) => f.text).join(), '和声');
      expect(frags.first.startMs, 200);
    });

    test('text in parentheses that does not wrap the whole line is not a background vocal', () {
      final groups = parseLyricGroups(
        content: '[00:00.000]这是（插注）一句话\n',
        format: 'lrc',
      );
      expect(groups.single.isBG, isFalse);
      expect(groups.single.original.text, '这是（插注）一句话');
    });
  });

  group('QRC (QQ Music syllables) parsing', () {
    test('unwraps the XML shell and converts absolute word times to relative offsets', () {
      const xml =
          '<?xml version="1.0" encoding="utf-8"?>\n'
          '<QrcInfos>\n<QrcHeadInfo SaveTime="1" Version="100"/>\n'
          '<LyricInfo LyricCount="1">\n'
          '<Lyric_1 LyricType="1" LyricContent="[ti:测试]\n'
          '[0,1000]看(0,500)清(500,500)\n'
          '[1000,1000]了(1000,1000)"/>\n'
          '</LyricInfo>\n</QrcInfos>\n';
      final groups = parseLyricGroups(content: xml, format: 'qrc');
      expect(groups, hasLength(2));
      expect(groups[0].original.timeMs, 0);
      expect(groups[0].original.text, '看清');
      expect(groups[1].original.timeMs, 1000);
      expect(groups[1].original.text, '了');
      // 字级时间为绝对毫秒 → 片段必须是行内相对偏移。
      final frags = groups[0].fragments!;
      expect(frags.map((f) => f.text).join(), '看清');
      expect(frags[0].startMs, 0);
      expect(frags[0].durationMs, 500);
      expect(frags[1].startMs, 500);
      expect(groups[1].fragments!.single.startMs, 0);
    });

    test('plain-text QRC (no XML) parses too', () {
      final groups = parseLyricGroups(
        content: '[0,1000]看(0,500)清(500,500)\n',
        format: 'qrc',
      );
      expect(groups.single.original.text, '看清');
      expect(groups.single.fragments, hasLength(2));
    });

    test('bare parentheses in word text stay as body (only "(" followed by a digit counts as timing)', () {
      // 时间标记后的 ")" 是正文；被跳过的裸 "(" 也是正文。
      final a = parseLyricGroups(
        content: '[0,2000]a(0,500))(500,500)b(1000,500)\n',
        format: 'qrc',
      );
      expect(a.single.original.text, 'a)b');
      expect(a.single.fragments!.map((f) => f.text).toList(), ['a', ')', 'b']);
      final b = parseLyricGroups(
        content: '[0,2000]a((0,500)(b(500,500)\n',
        format: 'qrc',
      );
      expect(b.single.original.text, '(a(b');
    });

    test('non-QRC content (mislabeled format) does not swallow plain LRC', () {
      final groups = parseLyricGroups(
        content: '[00:01.000]Hello\n[00:03.000]World\n',
        format: 'lrc',
      );
      expect(groups.map((g) => g.original.text).toList(), ['Hello', 'World']);
    });

    test('a romanization sub-line that is QRC XML is parsed by romajiFormat', () {
      const roma =
          '<?xml version="1.0" encoding="utf-8"?>\n'
          '<QrcInfos><LyricInfo><Lyric_1 LyricType="1" '
          'LyricContent="[ti:x]\n[0,1000]kimi(0,500)no(500,500)"/>'
          '</LyricInfo></QrcInfos>';
      final groups = parseLyricGroups(
        content: '[0,1000]君(0,500)の(500,500)\n',
        format: 'qrc',
        romaji: roma,
        romajiFormat: 'qrc',
      );
      expect(groups.single.original.text, '君の');
      expect(groups.single.romaji, 'kimino');
    });
  });

  group('enhanced LRC / ESLRC / inline harmony', () {
    test('ESLRC: <mm:ss.xxx>char parses into per-syllable segments (relative to line start)', () {
      final groups = parseLyricGroups(
        content: '[00:00.00]<00:00.00>A<00:01.00>B<00:02.00>',
        format: 'lrc',
      );
      final g = groups.single;
      expect(g.original.timeMs, 0);
      expect(g.original.text, 'AB');
      final f = g.fragments!;
      expect(f.map((e) => e.text).join(), 'AB');
      expect(f[0].startMs, 0);
      expect(f[0].durationMs, 1000);
      expect(f[1].startMs, 1000);
      expect(g.endMs, 2000);
    });

    test('enhanced LRC: inline [mm:ss]char parses into per-syllable segments', () {
      final groups = parseLyricGroups(
        content: '[00:01.00]你[00:01.40]好[00:01.80]吗\n[00:03.00]下一句\n',
        format: 'lrc',
      );
      expect(groups, hasLength(2));
      final g = groups.first;
      expect(g.original.timeMs, 1000);
      expect(g.original.text, '你好吗');
      expect(g.fragments!.map((f) => f.text).join(), '你好吗');
      expect(g.fragments!.map((f) => f.startMs).toList(), [0, 400, 800]);
      expect(groups[1].fragments, isNull);
    });

    test('bare multi-timestamps (no text between tags) still duplicate the line', () {
      final groups = parseLyricGroups(
        content: '[00:01.00][00:03.00]重复行\n[00:02.00]第二行\n',
        format: 'lrc',
      );
      expect(groups.map((g) => g.original.timeMs).toList(), [1000, 2000, 3000]);
      expect(groups.map((g) => g.original.text).toList(), [
        '重复行',
        '第二行',
        '重复行',
      ]);
      expect(groups.every((g) => g.fragments == null), isTrue);
    });

    test('a trailing inline harmony (plain line) splits into a same-time background sub-line', () {
      final groups = parseLyricGroups(
        content: '[00:10.00]主歌词（和声）\n[00:20.00]下一句\n',
        format: 'lrc',
      );
      expect(groups, hasLength(3));
      final main = groups[0];
      final bg = groups[1];
      expect(main.isBG, isFalse);
      expect(main.original.text, '主歌词');
      expect(main.endMs, 20000); // 同时间背景子行不截断主行窗口
      expect(bg.isBG, isTrue);
      expect(bg.original.text, '和声');
      expect(bg.original.timeMs, 10000);
      expect(groups[2].original.text, '下一句');
    });

    test('a trailing inline harmony (syllable line) yields a background sub-line with relative segments', () {
      final groups = parseLyricGroups(
        content:
            '[00:10.000]<0,500>主<500,500>歌'
            '<1000,500>（<1500,500>和<2000,500>声<2500,500>）\n',
        format: 'yrc',
      );
      expect(groups, hasLength(2));
      final main = groups[0];
      final bg = groups[1];
      expect(main.original.text, '主歌');
      expect(main.endMs, 11500);
      expect(bg.isBG, isTrue);
      expect(bg.original.timeMs, 11500);
      expect(bg.original.text, '和声');
      // 背景片段相对背景行自身时间。
      expect(bg.fragments!.map((f) => f.startMs).toList(), [0, 500]);
    });

    test('Japanese furigana (kanji plus kana) is not split into harmony', () {
      final groups = parseLyricGroups(
        content: '[00:10.00]漢字（かんじ）のうた\n',
        format: 'lrc',
      );
      expect(groups.single.isBG, isFalse);
      expect(groups.single.original.text, '漢字（かんじ）のうた');
    });
  });

  group('per-syllable render geometry', () {
    test('syllable boxes center on the whole line and increase in text order', () {
      final r = buildLyricsFragmentRender(
        fragments: const [
          LyricFragment(text: '逐', startMs: 0, durationMs: 1000),
          LyricFragment(text: '字', startMs: 1000, durationMs: 1000),
          LyricFragment(text: '高', startMs: 2000, durationMs: 1000),
          LyricFragment(text: '亮', startMs: 3000, durationMs: 1000),
        ],
        lineText: '逐字高亮',
        fontFamily: null,
        fontSize: 18,
        weight: FontWeight.w600,
        maxWidth: 376,
        played: const Color(0xFFFFFFFF),
        unsungAlpha: 0.4,
        litAlpha: 1.0,
      );
      expect(r, isNotNull);
      expect(r!.length, 4);
      for (var i = 1; i < r.length; i++) {
        expect(r.boxes[i].left, greaterThanOrEqualTo(r.boxes[i - 1].left));
      }
      expect(r.width, closeTo(376, 0.01));
      expect(r.height, greaterThan(0));
    });

    test('inconsistent whole-line text and segment concat -> null (falls back to whole-line drawing)', () {
      final r = buildLyricsFragmentRender(
        fragments: const [LyricFragment(text: '逐', startMs: 0)],
        lineText: '完全不同的文本',
        fontFamily: null,
        fontSize: 18,
        weight: FontWeight.w600,
        maxWidth: 376,
        played: const Color(0xFFFFFFFF),
        unsungAlpha: 0.4,
        litAlpha: 1.0,
      );
      expect(r, isNull);
    });

    test('empty segment list -> null', () {
      final r = buildLyricsFragmentRender(
        fragments: const [],
        lineText: '',
        fontFamily: null,
        fontSize: 18,
        weight: FontWeight.w600,
        maxWidth: 376,
        played: const Color(0xFFFFFFFF),
        unsungAlpha: 0.4,
        litAlpha: 1.0,
      );
      expect(r, isNull);
    });
  });

  group('line vertical spring policy (AMLL getPosYSpringPolicy)', () {
    double zeta(double stiffness, double damping, double mass) =>
        damping / (2 * math.sqrt(stiffness * mass));

    test('seek / interlude / no gap -> slow, song end -> medium', () {
      for (final p in [
        resolvePosYSpringPolicy(seeking: true),
        resolvePosYSpringPolicy(interludeActive: true),
        resolvePosYSpringPolicy(intervalMs: null),
      ]) {
        expect(p.stiffness, kSlowSpringStiffness);
        expect(p.damping, kSlowSpringDamping);
      }
      final end = resolvePosYSpringPolicy(intervalMs: 300, endOfSong: true);
      expect(end.stiffness, kMediumSpringStiffness);
      expect(end.damping, kMediumSpringDamping);
      // Seek/间奏优先于歌末判断。
      final both = resolvePosYSpringPolicy(
        seeking: true,
        intervalMs: 300,
        endOfSong: true,
      );
      expect(both.stiffness, kSlowSpringStiffness);
    });

    test('normal playback adapts to the gap: a shorter gap means higher stiffness', () {
      final fast = resolvePosYSpringPolicy(intervalMs: 100);
      final mid = resolvePosYSpringPolicy(intervalMs: 400);
      final slow = resolvePosYSpringPolicy(intervalMs: 800);
      expect(fast.stiffness, closeTo(kSpringMaxStiffness, 0.01));
      expect(slow.stiffness, closeTo(kSpringMinStiffness, 0.01));
      expect(mid.stiffness, greaterThan(slow.stiffness));
      expect(mid.stiffness, lessThan(fast.stiffness));
      // 超出范围被钳制。
      expect(resolvePosYSpringPolicy(intervalMs: 20).stiffness, fast.stiffness);
      expect(
        resolvePosYSpringPolicy(intervalMs: 5000).stiffness,
        slow.stiffness,
      );
    });

    test('damping = sqrt(stiffness) x 2.2, damping ratio ~ 1.1 (slightly overdamped, no overshoot)', () {
      for (final interval in [100, 250, 400, 600, 800]) {
        final p = resolvePosYSpringPolicy(intervalMs: interval);
        expect(
          p.damping,
          closeTo(math.sqrt(p.stiffness) * kSpringDampingMultiplier, 1e-9),
        );
        final z = zeta(p.stiffness, p.damping, p.mass);
        expect(z, greaterThan(1.0), reason: 'interval=$interval zeta=$z should be overdamped');
        expect(z, lessThan(1.3));
      }
    });
  });

  group('lyrics spacing (aligned with AMLL CSS metrics)', () {
    test('spacing / line height constants match AMLL', () {
      expect(kLyricLineHeightEm, 1.2);
      expect(kLyricLineGapEm, 1.0);
      // AMLL 的主行/译文/音译是 `.lyricLine` 内的块级兄弟，没有 flex gap。
      expect(kLyricTranslationGapEm, 0);
      expect(kLyricTranslationFontScale, 0.5);
      expect(kLyricTranslationLineHeightEm, 1.5);
      expect(lyricTranslationFontSize(14), 10); // 下限 10px
      expect(lyricTranslationFontSize(38), 19);
    });

    test('center distance of adjacent lines = line height + 1.0em spacing', () {
      const fs = 20.0;
      const h = <double>[fs * kLyricLineHeightEm, fs * kLyricLineHeightEm];
      final centers = computeCenters(h, gapPx: fs * kLyricLineGapEm);
      expect(
        centers[1] - centers[0],
        closeTo(h[0] + fs * kLyricLineGapEm, 1e-9),
      );
    });

    test('background vocal lines do not overlap the next main line (auxiliary word overlap regression)', () {
      const fs = 20.0;
      const gap = fs * kLyricLineGapEm;
      // 主行 → 和声（0.7 字号）→ 下一主行。
      final h = <double>[
        fs * kLyricLineHeightEm,
        fs * kBgFontScale * kLyricLineHeightEm,
        fs * kLyricLineHeightEm,
      ];
      final c = computeCenters(h, gapPx: gap, isBg: const [false, true, false]);
      // 相邻行块的上下边界不能相交。
      expect(
        (c[1] - h[1] / 2) - (c[0] + h[0] / 2),
        closeTo(gap * 0.4, 1e-9),
        reason: 'harmony hugs the main line (0.4x line spacing)',
      );
      expect(
        (c[2] - h[2] / 2) - (c[1] + h[1] / 2),
        closeTo(gap, 1e-9),
        reason: 'the next main line must follow the harmony instead of stacking on it',
      );
      expect(c[2] - c[1], greaterThan((h[1] + h[2]) / 2));
    });

    test('romanization counts toward line height (main + romanization + translation, order matches drawing)', () {
      const fs = 20.0;
      final groups = [
        const LyricGroup(
          original: LyricLine(timeMs: 0, text: '主行'),
          translation: 'translation',
          romaji: 'romaji line',
        ),
      ];
      final mainH = fs * kLyricLineHeightEm;
      final subH = lyricTranslationFontSize(fs) * kLyricTranslationLineHeightEm;
      final noSub = computeLineHeights(groups, fontSize: fs, maxWidth: 400);
      expect(noSub.single, closeTo(mainH + subH, 0.01));

      final withRoma = computeLineHeights(
        groups,
        fontSize: fs,
        maxWidth: 400,
        showRomanization: true,
      );
      expect(withRoma.single, closeTo(mainH + 2 * subH, 0.01));

      // 关闭音译/翻译后只剩主行。
      final bare = computeLineHeights(
        groups,
        fontSize: fs,
        maxWidth: 400,
        showTranslation: false,
        showRomanization: false,
      );
      expect(bare.single, closeTo(mainH, 0.01));
    });
  });

  group('romaji and background vocals coexist', () {
    test('parsing: translation / romanization attach to the main line by time while background vocal lines do not', () {
      final groups = parseLyricGroups(
        content: '[00:00.000]主句\n[00:02.000]（和声）\n',
        format: 'lrc',
        translation: '[00:00.000]trans\n[00:02.000]bg trans\n',
        romaji: '[00:00.000]roma\n[00:02.000]bg roma\n',
      );
      expect(groups, hasLength(2));
      expect(groups[0].translation, 'trans');
      expect(groups[0].romaji, 'roma');
      expect(groups[0].isBG, isFalse);
      expect(groups[1].isBG, isTrue);
      expect(groups[1].translation, isNull);
      expect(groups[1].romaji, isNull);
    });

    test('profanity restore keeps romaji and isBG when rebuilding a LyricGroup', () {
      final groups = [
        const LyricGroup(
          original: LyricLine(timeMs: 0, text: 'f**k'),
          translation: 'f**k tr',
          romaji: 'f**k ro',
          endMs: 1000,
          isBG: true,
          isDuet: true,
        ),
      ];
      final out = const LyricPipeline([UncensorLyricProcessor()])
          .process(groups, const LyricProcessContext(uncensor: true));
      expect(out, hasLength(1));
      expect(out.single.isBG, isTrue, reason: 'isBG must be preserved');
      expect(out.single.romaji, 'f**k ro', reason: 'romaji must be preserved');
      expect(out.single.isDuet, isTrue, reason: 'the duet mark must be preserved');
      expect(out.single.endMs, 1000);
    });
  });

  group('lyrics wall (AMLL engine)', () {
    testWidgets('the clock advances by vsync interpolation while playing', (tester) async {
      final groups = buildGroups(50);
      await tester.pumpWidget(buildWall(groups, 5000, playing: true));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final s = stateOf(tester);
      final ms = s.debugClockMs() as int;
      expect(ms, greaterThanOrEqualTo(5000));
      expect(ms, lessThanOrEqualTo(5000 + kLyricsClockMaxExtrapolateMs));
    });

    testWidgets('the clock equals the authoritative position while paused', (tester) async {
      final groups = buildGroups(50);
      await tester.pumpWidget(buildWall(groups, 5000));
      await settle(tester);
      expect(stateOf(tester).debugClockMs(), 5000);
    });

    testWidgets('the active line fades to 1 and the others to 0', (tester) async {
      final groups = buildGroups(30);
      await tester.pumpWidget(buildWall(groups, 5000));
      await settle(tester);
      final fade = (stateOf(tester) as dynamic).debugFade() as List<double>;
      expect(fade[5], closeTo(1.0, 0.05));
      expect(fade[4], lessThan(0.05));
      expect(fade[6], lessThan(0.05));
    });

    testWidgets('inactive lines scale 0.97 and the active line 1.0', (tester) async {
      final groups = buildGroups(30);
      await tester.pumpWidget(buildWall(groups, 5000));
      await settle(tester);
      dynamic s = stateOf(tester);
      final scale = s.debugScale() as List<double>;
      expect(scale[5], closeTo(1.0, 1e-3));
      expect(scale[4], closeTo(0.97, 1e-3));
      expect(scale[8], closeTo(0.97, 1e-3));

      // 关闭缩放后全部为 1。
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 500,
              child: AmllPhysicsWall(
                groups: groups,
                positionMs: 5000,
                enableScale: false,
                onSeek: (_) {},
              ),
            ),
          ),
        ),
      );
      await settle(tester);
      s = stateOf(tester);
      expect((s.debugScale() as List<double>)[4], closeTo(1.0, 1e-3));
    });

    testWidgets('all lines but the highlight are blurred (radius 1 + distance, capped at 5 px)', (tester) async {
      final groups = buildGroups(40);
      await tester.pumpWidget(buildWall(groups, 20000));
      await settle(tester);
      dynamic s = stateOf(tester);
      final blur = s.debugBlur() as List<double>;
      final ws = s.debugWindowStart() as int;
      final we = s.debugWindowEnd() as int;
      expect(we - ws, greaterThan(6), reason: 'the window should cover several rows near the viewport');
      // 窗口内：只有高亮行不模糊，其余按 AMLL `resolveBlurLevel = min(5, 1+距离)`。
      // 窗口外的行不参与渲染（停驻），不在此断言范围。
      for (var i = ws; i < we; i++) {
        final d = (i - 20).abs();
        final expected = d == 0 ? 0.0 : math.min(5.0, 1.0 + d);
        expect(blur[i], closeTo(expected, 0.1), reason: 'row $i ($d rows from the highlight)');
      }
    });

    testWidgets('no line is highlighted during an interlude (no more three dots)', (tester) async {
      final groups = [
        LyricGroup(
          original: const LyricLine(timeMs: 0, text: '第一句'),
          endMs: 2000,
          fragments: const [
            LyricFragment(text: '第', startMs: 0, durationMs: 500),
            LyricFragment(text: '一', startMs: 500, durationMs: 500),
            LyricFragment(text: '句', startMs: 1000, durationMs: 500),
          ],
        ),
        LyricGroup(
          original: const LyricLine(timeMs: 12000, text: '第二句'),
          endMs: 14000,
        ),
      ];
      // 间奏中段
      await tester.pumpWidget(buildWall(groups, 6000));
      await settle(tester);
      dynamic s = stateOf(tester);
      expect(s.debugActive(), -1);
      // 锚点停在间奏前一行。
      expect(s.debugAnchor(), 0);

      // 回到第一行
      await tester.pumpWidget(buildWall(groups, 500));
      await settle(tester);
      s = stateOf(tester);
      expect(s.debugActive(), 0);
    });

    testWidgets('a very long intro (before the first line) anchors the interlude at 0', (tester) async {
      final groups = [
        LyricGroup(
          original: const LyricLine(timeMs: 20000, text: '第一句'),
          endMs: 21000,
        ),
      ];
      await tester.pumpWidget(buildWall(groups, 9000));
      await settle(tester);
      dynamic s = stateOf(tester);
      expect(s.debugActive(), -1);
      expect(s.debugAnchor(), 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the syllable sweep path does not throw and the syllable cache stays bounded', (tester) async {
      final groups = [
        LyricGroup(
          original: const LyricLine(timeMs: 0, text: '逐字高亮'),
          endMs: 5000,
          fragments: const [
            LyricFragment(text: '逐', startMs: 0, durationMs: 1000),
            LyricFragment(text: '字', startMs: 1000, durationMs: 1000),
            LyricFragment(text: '高', startMs: 2000, durationMs: 1000),
            LyricFragment(text: '亮', startMs: 3000, durationMs: 1000),
          ],
        ),
        LyricGroup(
          original: const LyricLine(timeMs: 5000, text: '下一行'),
          endMs: 9000,
        ),
      ];
      await tester.pumpWidget(buildWall(groups, 500, playing: true));
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      dynamic s = stateOf(tester);
      expect(s.debugFragCacheEntries() as int, greaterThan(0));
      expect(s.debugFragCacheEntries() as int, lessThan(8));
      expect(tester.takeException(), isNull);
    });

    testWidgets('feathered sweep: the sung part is clearly brighter than the unsung part', (tester) async {
      tester.view.physicalSize = const Size(420, 200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const key = ValueKey('sweep');
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: key,
            child: Container(
              color: const Color(0xFF101018),
              child: SizedBox(
                width: 420,
                height: 200,
                child: AmllPhysicsWall(
                  groups: [
                    LyricGroup(
                      original: const LyricLine(timeMs: 0, text: 'AABB'),
                      endMs: 4000,
                      fragments: const [
                        LyricFragment(text: 'A', startMs: 0, durationMs: 1000),
                        LyricFragment(
                          text: 'A',
                          startMs: 1000,
                          durationMs: 1000,
                        ),
                        LyricFragment(
                          text: 'B',
                          startMs: 2000,
                          durationMs: 1000,
                        ),
                        LyricFragment(
                          text: 'B',
                          startMs: 3000,
                          durationMs: 1000,
                        ),
                      ],
                    ),
                  ],
                  positionMs: 2500,
                  fontSize: 22,
                  blurQuality: LyricsBlurQuality.off,
                  enableScale: false,
                  alignFraction: 0.5,
                  onSeek: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(key),
      );
      var left = 0;
      var right = 0;
      await tester.runAsync(() async {
        final img = await boundary.toImage(pixelRatio: 1);
        final raw = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
        final b = raw!.buffer.asUint8List();
        int lum(int x, int y) => b[(y * img.width + x) * 4];
        for (var y = 90; y <= 110; y++) {
          for (var x = 174; x <= 186; x++) {
            if (lum(x, y) > left) left = lum(x, y);
          }
          for (var x = 234; x <= 246; x++) {
            if (lum(x, y) > right) right = lum(x, y);
          }
        }
      });
      // 已唱部分 ≈ 播放色全亮；未唱部分 ≈ 播放色 × 0.4。
      expect(left, greaterThan(150), reason: 'the sung part should be bright ($left)');
      expect(right, lessThan(130), reason: 'the unsung part should be dimmed ($right)');
      expect(left - right, greaterThan(60));
    });

    testWidgets('translation syllables: the active line translation uses the syllable render path', (tester) async {
      final groups = [
        LyricGroup(
          original: const LyricLine(timeMs: 0, text: '主行'),
          translation: 'AAAA BBBB CCCC DDDD',
          translationFragments: const [
            LyricFragment(text: 'AAAA ', startMs: 0, durationMs: 1000),
            LyricFragment(text: 'BBBB ', startMs: 1000, durationMs: 1000),
            LyricFragment(text: 'CCCC ', startMs: 2000, durationMs: 1000),
            LyricFragment(text: 'DDDD', startMs: 3000, durationMs: 1000),
          ],
          endMs: 4000,
        ),
      ];
      await tester.pumpWidget(buildWall(groups, 500, showTranslation: true));
      await settle(tester);
      dynamic s = stateOf(tester);
      expect(s.debugSubFragCacheEntries(), greaterThan(0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('translation feathered sweep: the sung translation is clearly brighter than the unsung one', (tester) async {
      tester.view.physicalSize = const Size(420, 260);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const key = ValueKey('trans-sweep');
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: key,
            child: Container(
              color: const Color(0xFF101018),
              child: SizedBox(
                width: 420,
                height: 260,
                child: AmllPhysicsWall(
                  groups: [
                    LyricGroup(
                      original: const LyricLine(timeMs: 0, text: '主行'),
                      translation: 'AAAA BBBB CCCC DDDD',
                      translationFragments: const [
                        LyricFragment(
                          text: 'AAAA ',
                          startMs: 0,
                          durationMs: 1000,
                        ),
                        LyricFragment(
                          text: 'BBBB ',
                          startMs: 1000,
                          durationMs: 1000,
                        ),
                        LyricFragment(
                          text: 'CCCC ',
                          startMs: 2000,
                          durationMs: 1000,
                        ),
                        LyricFragment(
                          text: 'DDDD',
                          startMs: 3000,
                          durationMs: 1000,
                        ),
                      ],
                      endMs: 4000,
                    ),
                  ],
                  positionMs: 500,
                  fontSize: 22,
                  blurQuality: LyricsBlurQuality.off,
                  enableScale: false,
                  alignFraction: 0.5,
                  onSeek: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(key),
      );
      var left = 0;
      var right = 0;
      await tester.runAsync(() async {
        final img = await boundary.toImage(pixelRatio: 1);
        final raw = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
        final b = raw!.buffer.asUint8List();
        int lum(int x, int y) => b[(y * img.width + x) * 4];
        // 主行+翻译整块居中（主行 y≈109..135，翻译 y≈135..151，两者直接
        // 堆叠、无 flex gap）；已唱的 'AAAA ' 在左侧，其余在右侧。
        for (var y = 137; y <= 149; y++) {
          for (var x = 108; x <= 140; x++) {
            if (lum(x, y) > left) left = lum(x, y);
          }
          for (var x = 220; x <= 300; x++) {
            if (lum(x, y) > right) right = lum(x, y);
          }
        }
      });
      expect(left, greaterThan(150), reason: 'the sung translation should be bright ($left)');
      expect(right, lessThan(110), reason: 'the unsung translation should be dimmed ($right)');
      expect(left - right, greaterThan(40));
    });

    testWidgets('main line with translation / romanization is centered as a block and auxiliary rows do not reuse the previous sub-line space', (tester) async {
      tester.view.physicalSize = const Size(420, 320);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const key = ValueKey('block-anchor');
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: key,
            child: Container(
              color: const Color(0xFF101018),
              child: SizedBox(
                width: 420,
                height: 320,
                child: AmllPhysicsWall(
                  groups: [
                    LyricGroup(
                      original: const LyricLine(timeMs: 0, text: '主行'),
                      translation: 'translation line',
                      romaji: 'romaji line here',
                      endMs: 3000,
                    ),
                    LyricGroup(
                      original: const LyricLine(timeMs: 3000, text: '和声'),
                      isBG: true,
                      endMs: 6000,
                    ),
                  ],
                  positionMs: 0,
                  fontSize: 26,
                  showRomanization: true,
                  blurQuality: LyricsBlurQuality.off,
                  enableScale: false,
                  alignFraction: 0.5,
                  onSeek: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      dynamic s = stateOf(tester);
      final y = s.debugY() as List<double>;
      final h = s.debugHeights() as List<double>;
      // 上一行整块下边界 → 辅词行上边界之间的纯间距带。
      final from = (y[0] + h[0] / 2 + 1).ceil();
      final to = (y[1] - h[1] / 2 - 1).floor();
      expect(to, greaterThan(from), reason: 'auxiliary rows must keep a gap from the previous line');
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(key),
      );
      await tester.runAsync(() async {
        final img = await boundary.toImage(pixelRatio: 1);
        final raw = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
        final b = raw!.buffer.asUint8List();
        var maxLum = 0;
        for (var row = from; row <= to; row++) {
          for (var x = 0; x < img.width; x++) {
            final l = b[(row * img.width + x) * 4];
            if (l > maxLum) maxLum = l;
          }
        }
        // 旧实现把主行按自身高度居中，子行整体下探进这条间距带，正好压到
        // 只留 0.4× 行距的辅词行上。
        expect(
          maxLum,
          lessThan(60),
          reason: 'no glyphs of the previous line translation / romanization inside the gap band (maxLum=$maxLum)',
        );
      });
      expect(tester.takeException(), isNull);
    });

    testWidgets('romanization counts toward line height and renders normally (with translation, using the romaji capability from main)', (tester) async {
      final groups = [
        LyricGroup(
          original: const LyricLine(timeMs: 0, text: '主行'),
          translation: 'translation line',
          romaji: 'romaji line here',
          endMs: 3000,
        ),
        LyricGroup(
          original: const LyricLine(timeMs: 3000, text: '下一行'),
          endMs: 6000,
        ),
      ];
      await tester.pumpWidget(buildWall(groups, 0, showRomanization: true));
      await settle(tester);
      dynamic s = stateOf(tester);
      final withSub = s.debugHeights() as List<double>;
      // 两条附属小字（音译 + 译文）显著抬高该行。
      expect(withSub[0], greaterThan(withSub[1] * 1.5));
      expect(tester.takeException(), isNull);

      // 关闭音译后该行变矮。
      await tester.pumpWidget(buildWall(groups, 0, showRomanization: false));
      await settle(tester);
      s = stateOf(tester);
      final withoutRoma = s.debugHeights() as List<double>;
      expect(withoutRoma[0], lessThan(withSub[0]));
      expect(tester.takeException(), isNull);
    });

    testWidgets('viewport window: only rows inside the visible window animate and rows outside stay parked without full measurement', (tester) async {
      final groups = buildGroups(600);
      await tester.pumpWidget(buildWall(groups, 300 * 1000));
      await settle(tester);
      dynamic s = stateOf(tester);
      final ws = s.debugWindowStart() as int;
      final we = s.debugWindowEnd() as int;
      expect(ws, greaterThan(0), reason: 'a long song should only window the area near the viewport, not start from the beginning');
      expect(we - ws, lessThan(80), reason: 'the window only covers the viewport +/- margin and does not grow with song length');
      // 按需测量：只为窗口附近的行排版，不整首排版
      expect(s.debugMeasuredCount() as int, lessThan(80));
      // 窗口外的行精确停驻在目标位置（不参与每帧弹簧求解）
      final y = s.debugY() as List<double>;
      final centers = s.debugCenters() as List<double>;
      final anchor = s.debugAnchor() as int;
      double target(int i) => centers[i] - (centers[anchor] - 500 * 0.5);
      for (final i in <int>[0, 1, ws - 1, we, 300, 599]) {
        if (i < 0 || i >= groups.length || (i >= ws && i < we)) continue;
        expect(y[i], closeTo(target(i), 0.01), reason: 'row $i outside the window should stay parked at its target');
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('the row window adapts to viewport height (a taller window covers more rows)', (tester) async {
      final groups = buildGroups(600);
      int windowSize(dynamic s) =>
          (s.debugWindowEnd() as int) - (s.debugWindowStart() as int);
      await tester.pumpWidget(buildWall(groups, 300 * 1000, height: 260));
      await settle(tester);
      final small = windowSize(stateOf(tester));
      await tester.pumpWidget(buildWall(groups, 300 * 1000, height: 1200));
      await settle(tester);
      final big = windowSize(stateOf(tester));
      expect(big, greaterThan(small), reason: 'the margin scales with viewport height: $small -> $big');
      expect(tester.takeException(), isNull);
    });

    testWidgets('on-screen rows (including long rows only half visible) must all be inside the animation window', (tester) async {
      // 长短行混排：长行换行后会很高，用来验证"按行本体判定"。
      final groups = <LyricGroup>[
        for (var i = 0; i < 200; i++)
          LyricGroup(
            original: LyricLine(
              timeMs: i * 1000,
              text: i % 5 == 0
                  ? '这是一行很长的歌词内容它会在可用宽度内自动换行成好几行从而显著变高$i'
                  : '短行 $i',
            ),
            endMs: (i + 1) * 1000,
          ),
      ];
      await tester.pumpWidget(buildWall(groups, 60 * 1000));
      await settle(tester);
      dynamic s = stateOf(tester);
      final ws = s.debugWindowStart() as int;
      final we = s.debugWindowEnd() as int;
      final y = s.debugY() as List<double>;
      final heights = s.debugHeights() as List<double>;
      const viewH = 500.0;
      var visibleCount = 0;
      for (var i = 0; i < groups.length; i++) {
        final cy = y[i];
        final half = heights[i] / 2;
        final visible = cy + half >= 0 && cy - half <= viewH;
        if (!visible) continue;
        visibleCount++;
        expect(
          i >= ws && i < we,
          isTrue,
          reason: 'visible row $i (center=$cy, h=${heights[i]}) must be inside the window [$ws,$we)',
        );
      }
      expect(visibleCount, greaterThan(0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('fast line wraps are not hard cuts (they degrade to rigid wall scroll)', (tester) async {
      // 间隔 200ms 的密集歌词
      final fast = <LyricGroup>[
        for (var i = 0; i < 60; i++)
          LyricGroup(
            original: LyricLine(timeMs: i * 200, text: '第 $i 行'),
            endMs: (i + 1) * 200,
          ),
      ];
      await tester.pumpWidget(buildWall(fast, 20 * 200));
      await settle(tester);
      dynamic s = stateOf(tester);
      final anchor0 = s.debugAnchor() as int;
      // 只推进一行（+200ms，远低于 2000ms 的 seek 阈值）
      await tester.pumpWidget(buildWall(fast, (anchor0 + 1) * 200));
      await tester.pump(const Duration(milliseconds: 16));
      s = stateOf(tester);
      final anchor = s.debugAnchor() as int;
      final y = s.debugY() as List<double>;
      final centers = s.debugCenters() as List<double>;
      double target(int i) => centers[i] - (centers[anchor] - 500 * 0.5);
      expect(anchor, anchor0 + 1);
      expect(s.debugGlide(), isTrue, reason: 'a fast section should degrade to rigid wall scroll');
      expect(
        (y[anchor] - target(anchor)).abs(),
        greaterThan(0.5),
        reason: 'a fast wrap should be mid smooth scroll and must not hard cut',
      );
    });

    testWidgets('normal speed wraps still use the spring', (tester) async {
      final slow = buildGroups(60); // 每行 1000ms
      await tester.pumpWidget(buildWall(slow, 20 * 1000));
      await settle(tester);
      dynamic s = stateOf(tester);
      final anchor0 = s.debugAnchor() as int;
      await tester.pumpWidget(buildWall(slow, (anchor0 + 1) * 1000));
      await tester.pump(const Duration(milliseconds: 16));
      s = stateOf(tester);
      final anchor = s.debugAnchor() as int;
      final y = s.debugY() as List<double>;
      final centers = s.debugCenters() as List<double>;
      double target(int i) => centers[i] - (centers[anchor] - 500 * 0.5);
      expect(anchor, anchor0 + 1);
      expect(
        (y[anchor] - target(anchor)).abs(),
        greaterThan(0.5),
        reason: 'a normal-gap wrap should still be mid spring and must not be swallowed by snapping',
      );
    });

    testWidgets('fast wraps degrade to rigid wall scroll (cascade cancelled, spacing stays steady)', (tester) async {
      final fast = <LyricGroup>[
        for (var i = 0; i < 60; i++)
          LyricGroup(
            original: LyricLine(timeMs: i * 200, text: '第 $i 行'),
            endMs: (i + 1) * 200,
          ),
      ];
      await tester.pumpWidget(buildWall(fast, 20 * 200));
      await settle(tester);
      dynamic s = stateOf(tester);
      final anchor0 = s.debugAnchor() as int;
      await tester.pumpWidget(buildWall(fast, (anchor0 + 1) * 200));
      await tester.pump(const Duration(milliseconds: 16));

      s = stateOf(tester);
      expect(s.debugGlide(), isTrue, reason: 'a 200 ms gap should enter rigid wall scroll');
      final anchor = s.debugAnchor() as int;
      final y0 = s.debugY() as List<double>;
      final centers = s.debugCenters() as List<double>;
      // 取锚点上下各一行：刚性滚动期间它们之间的行距必须恒定。
      final a = math.max(0, anchor - 1);
      final b = math.min(y0.length - 1, anchor + 1);
      final gap0 = y0[a] - y0[b];
      final anchorY0 = y0[anchor];

      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
      s = stateOf(tester);
      final y1 = s.debugY() as List<double>;
      expect(y1[a] - y1[b], closeTo(gap0, 1e-6), reason: 'line spacing must not change during rigid wall scroll');
      expect(
        y1[anchor],
        isNot(closeTo(anchorY0, 1e-6)),
        reason: 'should be in continuous scroll, not teleporting or static',
      );
      final target = centers[anchor] - (centers[anchor] - 500 * 0.5);
      expect(
        (y1[anchor] - target).abs(),
        greaterThan(0.5),
        reason: 'a fast section should still scroll smoothly into place without a hard cut',
      );
    });

    testWidgets('slow wraps do not enter rigid scroll', (tester) async {
      final slow = buildGroups(60); // 每行 1000ms
      await tester.pumpWidget(buildWall(slow, 20 * 1000));
      await settle(tester);
      dynamic s = stateOf(tester);
      final anchor0 = s.debugAnchor() as int;
      await tester.pumpWidget(buildWall(slow, (anchor0 + 1) * 1000));
      await tester.pump(const Duration(milliseconds: 16));
      s = stateOf(tester);
      expect(s.debugGlide(), isFalse, reason: 'a 1000 ms gap should keep the per-line spring');
    });

    testWidgets('a 300 ms gap enters rigid scroll (threshold 350 ms)', (tester) async {
      final groups = <LyricGroup>[
        for (var i = 0; i < 60; i++)
          LyricGroup(
            original: LyricLine(timeMs: i * 300, text: '第 $i 行'),
            endMs: (i + 1) * 300,
          ),
      ];
      await tester.pumpWidget(buildWall(groups, 20 * 300));
      await settle(tester);
      dynamic s = stateOf(tester);
      final anchor0 = s.debugAnchor() as int;
      await tester.pumpWidget(buildWall(groups, (anchor0 + 1) * 300));
      await tester.pump(const Duration(milliseconds: 16));
      s = stateOf(tester);
      expect(s.debugGlide(), isTrue, reason: '300 ms <= 350 ms should degrade to rigid scroll');
    });

    testWidgets('a 400 ms gap does not enter rigid scroll', (tester) async {
      final groups = <LyricGroup>[
        for (var i = 0; i < 60; i++)
          LyricGroup(
            original: LyricLine(timeMs: i * 400, text: '第 $i 行'),
            endMs: (i + 1) * 400,
          ),
      ];
      await tester.pumpWidget(buildWall(groups, 20 * 400));
      await settle(tester);
      dynamic s = stateOf(tester);
      final anchor0 = s.debugAnchor() as int;
      await tester.pumpWidget(buildWall(groups, (anchor0 + 1) * 400));
      await tester.pump(const Duration(milliseconds: 16));
      s = stateOf(tester);
      expect(s.debugGlide(), isFalse, reason: '400 ms > 350 ms should keep the per-line spring');
    });

    testWidgets('rigid scroll exits with hysteresis after a fast section ends', (tester) async {
      final mixed = <LyricGroup>[
        for (var i = 0; i < 40; i++)
          LyricGroup(
            original: LyricLine(timeMs: i * 200, text: '快 $i'),
            endMs: (i + 1) * 200,
          ),
        for (var i = 40; i < 60; i++)
          LyricGroup(
            original: LyricLine(
              // 快歌段最后一行 7800ms；慢歌第一行留 1000ms 间隔（8800ms）。
              timeMs: 7800 + 1000 + (i - 40) * 1000,
              text: '慢 $i',
            ),
            endMs: 7800 + 1000 + (i - 39) * 1000,
          ),
      ];
      await tester.pumpWidget(buildWall(mixed, 38 * 200));
      await settle(tester);
      dynamic s = stateOf(tester);

      // 进入最后一行快歌：下一行间隔 1000ms，但当前间隔 200ms → 仍处于刚性滚动。
      await tester.pumpWidget(buildWall(mixed, 39 * 200));
      await tester.pump(const Duration(milliseconds: 16));
      s = stateOf(tester);
      expect(s.debugGlide(), isTrue);

      // 进入慢歌段：当前与下一行都 >450ms → 等共享弹簧收敛后交回逐行弹簧。
      await tester.pumpWidget(buildWall(mixed, 7800 + 1000));
      await tester.pump(const Duration(milliseconds: 16));
      await settle(tester, frames: 90);
      s = stateOf(tester);
      expect(s.debugGlide(), isFalse, reason: 'a slow section should exit rigid scroll and go back to the per-line spring');
    });

    testWidgets('hovering cancels blur (matches AMLL :hover filter: unset)', (tester) async {
      final groups = buildGroups(40);
      await tester.pumpWidget(buildWall(groups, 20000));
      await settle(tester);
      dynamic s = stateOf(tester);
      final before = s.debugBlur() as List<double>;
      expect(before[19], closeTo(2.0, 0.1), reason: 'neighboring rows are blurred when not hovered');

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.byType(AmllPhysicsWall)));
      await tester.pump();
      await settle(tester, frames: 90);
      s = stateOf(tester);
      final hovered = s.debugBlur() as List<double>;
      expect(hovered[19], 0, reason: 'blur should be cancelled on hover');
      expect(hovered[18], 0);

      // 移出后恢复失焦。
      await mouse.moveTo(const Offset(-50, -50));
      await tester.pump();
      await settle(tester, frames: 90);
      s = stateOf(tester);
      final after = s.debugBlur() as List<double>;
      expect(after[19], closeTo(2.0, 0.1), reason: 'blur should be restored after leaving');
      expect(tester.takeException(), isNull);
    });

    testWidgets('panel blur is the default tier: intensity converges to 1 and painting does not throw', (tester) async {
      final groups = buildGroups(40);
      await tester.pumpWidget(buildWall(groups, 20000));
      await settle(tester);
      final dynamic s = stateOf(tester);
      expect(s.debugBlurMode(), LyricsBlurMode.panel, reason: 'the panel tier is the default');
      expect(s.debugPanelBlur(), closeTo(1.0, 0.05), reason: 'panel intensity should ease to ~1');
      expect(tester.takeException(), isNull);
    });

    testWidgets('panel tier: hover drops intensity to 0 and it recovers on exit', (tester) async {
      final groups = buildGroups(40);
      await tester.pumpWidget(buildWall(groups, 20000));
      await settle(tester);
      expect((stateOf(tester) as dynamic).debugPanelBlur(), closeTo(1.0, 0.05));

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.byType(AmllPhysicsWall)));
      await tester.pump();
      await settle(tester, frames: 90);
      expect(
        (stateOf(tester) as dynamic).debugPanelBlur(),
        closeTo(0.0, 0.02),
        reason: 'panel blur should drop to zero on hover (matches :hover filter: unset)',
      );

      await mouse.moveTo(const Offset(-50, -50));
      await tester.pump();
      await settle(tester, frames: 90);
      expect((stateOf(tester) as dynamic).debugPanelBlur(), closeTo(1.0, 0.05));
      expect(tester.takeException(), isNull);
    });

    testWidgets('the per-line tier can be forced: it blurs by distance and painting does not throw', (tester) async {
      final groups = buildGroups(40);
      await tester.pumpWidget(buildWall(groups, 20000));
      await settle(tester);
      (stateOf(tester) as dynamic).debugForceBlurMode(LyricsBlurMode.perLine);
      await settle(tester, frames: 90);
      final dynamic s = stateOf(tester);
      expect(s.debugBlurMode(), LyricsBlurMode.perLine);
      expect(s.debugPanelBlur(), closeTo(0.0, 0.05), reason: 'the per-line tier does not use panel intensity');
      final blur = s.debugBlur() as List<double>;
      expect(blur[20], closeTo(0.0, 0.05));
      expect(blur[19], closeTo(2.0, 0.1));
      expect(blur[16], closeTo(5.0, 0.1));
      expect(tester.takeException(), isNull);
    });

    testWidgets('choosing off in settings keeps the panel intensity at 0', (tester) async {
      final groups = buildGroups(40);
      await tester.pumpWidget(
        buildWall(groups, 20000, blurQuality: LyricsBlurQuality.off),
      );
      await settle(tester);
      final dynamic s = stateOf(tester);
      expect(s.debugBlurMode(), LyricsBlurMode.off);
      expect(s.debugPanelBlur(), closeTo(0.0, 0.02));
      expect(tester.takeException(), isNull);
    });

    testWidgets('consecutive raster drops -> auto downgrade disables blur (down only, never back up)', (tester) async {
      final groups = buildGroups(40);
      // playing=true 让 ticker 常驻（降级只统计歌词墙在动的帧）。
      await tester.pumpWidget(buildWall(groups, 20000, playing: true));
      await settle(tester, frames: 10);
      final dynamic s = stateOf(tester);
      expect(s.debugBlurMode(), LyricsBlurMode.panel);

      for (var i = 0; i < 60; i++) {
        s.debugNoteFrame(rasterMs: 30.0, uiMs: 3.0);
      }
      await tester.pump(const Duration(milliseconds: 16));
      final dynamic after = stateOf(tester);
      expect(after.debugBlurDegraded(), isTrue, reason: 'sustained raster over budget should downgrade');
      expect(after.debugBlurMode(), LyricsBlurMode.off);
      await settle(tester, frames: 90);
      expect(
        (stateOf(tester) as dynamic).debugPanelBlur(),
        closeTo(0.0, 0.05),
        reason: 'panel intensity drops to zero after downgrading',
      );
      // 后续就算帧时间正常也不会自己升回来（避免画质抖动）。
      for (var i = 0; i < 60; i++) {
        after.debugNoteFrame(rasterMs: 6.0, uiMs: 3.0);
      }
      await tester.pump(const Duration(milliseconds: 16));
      expect((stateOf(tester) as dynamic).debugBlurMode(), LyricsBlurMode.off);
      expect(tester.takeException(), isNull);
    });

    testWidgets('UI thread jank does not trigger a blur downgrade (the blur is not at fault)', (tester) async {
      final groups = buildGroups(40);
      await tester.pumpWidget(buildWall(groups, 20000, playing: true));
      await settle(tester, frames: 10);
      final dynamic s = stateOf(tester);
      for (var i = 0; i < 60; i++) {
        s.debugNoteFrame(rasterMs: 30.0, uiMs: 20.0);
      }
      await tester.pump(const Duration(milliseconds: 16));
      expect((stateOf(tester) as dynamic).debugBlurDegraded(), isFalse);
      expect(
        (stateOf(tester) as dynamic).debugBlurMode(),
        LyricsBlurMode.panel,
      );
    });

    testWidgets('quality tier: pinned to per line and the explicit choice skips auto downgrade', (tester) async {
      final groups = buildGroups(40);
      await tester.pumpWidget(
        buildWall(
          groups,
          20000,
          playing: true,
          blurQuality: LyricsBlurQuality.quality,
        ),
      );
      await settle(tester, frames: 10);
      final dynamic s = stateOf(tester);
      expect(s.debugBlurMode(), LyricsBlurMode.perLine);
      for (var i = 0; i < 60; i++) {
        s.debugNoteFrame(rasterMs: 30.0, uiMs: 3.0);
      }
      await tester.pump(const Duration(milliseconds: 16));
      final dynamic after = stateOf(tester);
      expect(after.debugBlurDegraded(), isFalse, reason: 'an explicit tier does not auto downgrade');
      expect(after.debugBlurMode(), LyricsBlurMode.perLine);
      expect(tester.takeException(), isNull);
    });

    testWidgets('lightweight tier: zero-gaussian pseudo defocus and the explicit choice skips auto downgrade', (tester) async {
      final groups = buildGroups(40);
      await tester.pumpWidget(
        buildWall(
          groups,
          20000,
          playing: true,
          blurQuality: LyricsBlurQuality.lite,
        ),
      );
      await settle(tester, frames: 90);
      final dynamic s = stateOf(tester);
      expect(s.debugBlurMode(), LyricsBlurMode.lite);
      expect(s.debugPanelBlur(), closeTo(1.0, 0.05), reason: 'pseudo defocus intensity should reach the target');
      // 轻量档不跑高斯：逐行失焦值不参与渲染，但仍同步维护。
      for (var i = 0; i < 60; i++) {
        s.debugNoteFrame(rasterMs: 30.0, uiMs: 3.0);
      }
      await tester.pump(const Duration(milliseconds: 16));
      final dynamic after = stateOf(tester);
      expect(after.debugBlurDegraded(), isFalse);
      expect(after.debugBlurMode(), LyricsBlurMode.lite);
      expect(tester.takeException(), isNull, reason: 'the pseudo defocus path should not throw');
    });

    testWidgets('smooth tier: pinned to the panel tier and the explicit choice skips auto downgrade', (tester) async {
      final groups = buildGroups(40);
      await tester.pumpWidget(
        buildWall(
          groups,
          20000,
          playing: true,
          blurQuality: LyricsBlurQuality.fast,
        ),
      );
      await settle(tester, frames: 10);
      final dynamic s = stateOf(tester);
      expect(s.debugBlurMode(), LyricsBlurMode.panel);
      for (var i = 0; i < 60; i++) {
        s.debugNoteFrame(rasterMs: 30.0, uiMs: 3.0);
      }
      await tester.pump(const Duration(milliseconds: 16));
      final dynamic after = stateOf(tester);
      expect(after.debugBlurDegraded(), isFalse);
      expect(after.debugBlurMode(), LyricsBlurMode.panel);
      expect(after.debugPanelBlur(), greaterThan(0.5), reason: 'the panel tier still applies');
      expect(tester.takeException(), isNull);
    });

    testWidgets('the highlight follows continuous position jumps (progress dragging) while the wall slides smoothly', (tester) async {
      final groups = buildGroups(200); // 每行 1000ms
      await tester.pumpWidget(buildWall(groups, 20 * 1000));
      await settle(tester);
      dynamic s = stateOf(tester);
      // 模拟拖动：位置一次跳 5s（典型拖动步进），并保持暂停（拖动中不推进时钟）
      await tester.pumpWidget(buildWall(groups, 120 * 1000));
      await tester.pump(const Duration(milliseconds: 16));
      s = stateOf(tester);
      // 高亮立刻跟到新位置（不等动画）
      expect(s.debugActive(), 120);
      // 但整墙是"滑"过去的：锚点行一帧后还没到目标位（弹簧途中）
      final y = s.debugY() as List<double>;
      final centers = s.debugCenters() as List<double>;
      final anchor = s.debugAnchor() as int;
      double target(int i) => centers[i] - (centers[anchor] - 500 * 0.5);
      expect(anchor, 120);
      expect(
        (y[anchor] - target(anchor)).abs(),
        greaterThan(1.0),
        reason: 'dragging should slide smoothly to the target instead of teleporting',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('playback after rewinding: rows previously shown below must not stack onto the current line', (tester) async {
      // 回归：视口外的行被 park 停驻后，重新入窗时曾把停驻前的速度注入新运动，
      // 冲过目标、叠到当前行上（表现为「下方展示过的歌词在后方叠层/换行」）。
      final groups = buildGroups(60); // 每行 1000ms
      await tester.pumpWidget(buildWall(groups, 30 * 1000));
      await settle(tester);

      // 往回拖进度条（连续往回）。
      await tester.pumpWidget(buildWall(groups, 10 * 1000));
      await tester.pump(const Duration(milliseconds: 16));
      // 松手：先跳回旧播放位置（playing），再落到 seek 目标。
      await tester.pumpWidget(buildWall(groups, 30 * 1000, playing: true));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pumpWidget(buildWall(groups, 10 * 1000, playing: true));
      await settle(tester, frames: 200);

      // 继续播放，逐行推进：每个瞬间可见行都必须按行号单调排列。
      for (final p in [11, 12, 13]) {
        await tester.pumpWidget(buildWall(groups, p * 1000, playing: true));
        for (var f = 0; f < 3; f++) {
          for (var k = 0; k < 10; k++) {
            await tester.pump(const Duration(milliseconds: 16));
          }
          final s = stateOf(tester);
          final y = s.debugY() as List<double>;
          final h = s.debugHeights() as List<double>;
          final visible = <int>[
            for (var i = 0; i < y.length; i++)
              if (y[i] + h[i] / 2 >= 0 && y[i] - h[i] / 2 <= 500) i,
          ];
          for (var k = 1; k < visible.length; k++) {
            expect(
              y[visible[k]],
              greaterThan(y[visible[k - 1]]),
              reason: 'row ${visible[k]} stacked behind row ${visible[k - 1]}',
            );
          }
        }
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('background vocal lines take no separate vertical slot (their gap to the main line is smaller)', (tester) async {
      final groups = [
        LyricGroup(
          original: const LyricLine(timeMs: 0, text: '主句'),
          endMs: 3000,
        ),
        LyricGroup(
          original: const LyricLine(timeMs: 1000, text: '和声'),
          endMs: 4000,
          isBG: true,
        ),
        LyricGroup(
          original: const LyricLine(timeMs: 4000, text: '下一主句'),
          endMs: 7000,
        ),
      ];
      await tester.pumpWidget(buildWall(groups, 0));
      await settle(tester);
      dynamic s = stateOf(tester);
      final centers = s.debugCenters() as List<double>;
      final heights = s.debugHeights() as List<double>;
      final mainGap = centers[2] - centers[0];
      final bgGap = centers[1] - centers[0];
      // 背景行挂在主行下方（间距明显小于两个主行之间的距离）。
      expect(centers[1], greaterThan(centers[0]));
      expect(bgGap, lessThan(mainGap));
      // 相邻行块不得相交（辅词「重字」回归）。
      expect(
        centers[1] - centers[0],
        greaterThan((heights[0] + heights[1]) / 2),
      );
      expect(
        centers[2] - centers[1],
        greaterThan((heights[1] + heights[2]) / 2),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a same-time inline harmony sub-line does not steal the main line highlight', (tester) async {
      final groups = [
        LyricGroup(
          original: const LyricLine(timeMs: 0, text: '主歌词'),
          endMs: 3000,
        ),
        LyricGroup(
          original: const LyricLine(timeMs: 0, text: '和声'),
          endMs: 3000,
          isBG: true,
        ),
        LyricGroup(
          original: const LyricLine(timeMs: 3000, text: '下一句'),
          endMs: 6000,
        ),
      ];
      await tester.pumpWidget(buildWall(groups, 1500));
      await settle(tester);
      dynamic s = stateOf(tester);
      // 同时间的背景子行不参与激活判定 → 主行保持高亮。
      expect(s.debugActive(), 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a standalone harmony segment (not overlapping the main line) can still be the active line', (tester) async {
      final groups = [
        LyricGroup(
          original: const LyricLine(timeMs: 0, text: '主句'),
          endMs: 1000,
        ),
        LyricGroup(
          original: const LyricLine(timeMs: 1000, text: '和声段'),
          endMs: 4000,
          isBG: true,
        ),
        LyricGroup(
          original: const LyricLine(timeMs: 4000, text: '下一句'),
          endMs: 7000,
        ),
      ];
      await tester.pumpWidget(buildWall(groups, 2500));
      await settle(tester);
      dynamic s = stateOf(tester);
      expect(s.debugActive(), 1);
      expect(tester.takeException(), isNull);
    });
  });
}
