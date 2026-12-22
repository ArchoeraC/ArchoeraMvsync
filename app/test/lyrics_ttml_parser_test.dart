// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// [parseTtmlLyrics] / [parseTtmlTime] 回归测试（AMLL TTML，Apple 风格）。
///
/// 覆盖：真实样本（网易云 186016《晴天》62 行）、行时间推断、逐词片段
/// 与原文拼接不变量、译文语言择优、音译、背景人声行紧跟主行、时间解析。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/services/lyrics/lyric_line.dart';
import 'package:archoera_mvsync/services/lyrics/ttml_parser.dart';

/// 拼接某组的逐词文本（无片段时返回空串）。
String joinedFragments(LyricGroup g) =>
    g.fragments == null ? '' : g.fragments!.map((f) => f.text).join();

/// 用一个最小 `<tt>` 外壳包裹给定的 `<p>` / `<div>` 内容。
String wrap(String body) =>
    '<tt xmlns="http://www.w3.org/ns/ttml" '
    'xmlns:ttm="http://www.w3.org/ns/ttml#metadata">'
    '<body><div>$body</div></body></tt>';

void main() {
  group('parseTtmlTime', () {
    test('无冒号：秒 → 毫秒（四舍五入）', () {
      expect(parseTtmlTime('1.234s'), 1234);
      expect(parseTtmlTime('0.5s'), 500);
      expect(parseTtmlTime('2s'), 2000);
      expect(parseTtmlTime('0'), 0);
    });

    test('mm:ss / hh:mm:ss，小数右补零到 3 位后截断', () {
      expect(parseTtmlTime('00:29.231'), 29231);
      expect(parseTtmlTime('01:02.003'), 62003);
      expect(parseTtmlTime('00:00.5'), 500);
      expect(parseTtmlTime('0:00.5'), 500);
      expect(parseTtmlTime('00:00.1234'), 123);
      expect(parseTtmlTime('1:02:03.5'), 3723500);
      expect(parseTtmlTime('01:02:03.250'), 3723250);
    });

    test('空串 / 非法 → 0', () {
      expect(parseTtmlTime(''), 0);
      expect(parseTtmlTime('   '), 0);
      expect(parseTtmlTime('abc'), 0);
    });
  });

  group('真实样本：网易云 186016《晴天》', () {
    late String ttml;

    setUpAll(() {
      ttml = File('test/fixtures/ttml/qingtian.ttml').readAsStringSync();
    });

    test('62 行，首行文本 / 时间 / 逐词片段正确', () {
      final groups = parseTtmlLyrics(ttml);
      expect(groups.length, 62);

      final first = groups.first;
      expect(first.original.text, '故事的小黄花');
      expect(first.original.timeMs, 29231);
      expect(first.isBG, isFalse);

      expect(first.fragments, isNotNull);
      expect(joinedFragments(first), '故事的小黄花');
      expect(first.fragments!.first.startMs, 0);
      expect(first.fragments!.first.durationMs, 461);
    });

    test('全部逐词行满足「拼接 == 原文」不变量', () {
      final groups = parseTtmlLyrics(ttml);
      for (final g in groups) {
        if (g.fragments == null) continue;
        expect(joinedFragments(g).trim(), g.original.text.trim());
        // 片段相对行首非负、时长非负。
        for (final f in g.fragments!) {
          expect(f.startMs, greaterThanOrEqualTo(0));
          expect(f.durationMs, greaterThanOrEqualTo(0));
        }
      }
    });

    test('整表按行时间升序', () {
      final groups = parseTtmlLyrics(ttml);
      for (var i = 1; i < groups.length; i++) {
        expect(
          groups[i].original.timeMs,
          greaterThanOrEqualTo(groups[i - 1].original.timeMs),
        );
      }
    });
  });

  group('译文语言择优', () {
    String withTranslations(String spans) => wrap(
      '<p begin="00:01.000" end="00:02.000">'
      '<span begin="00:01.000" end="00:02.000">Hello</span>$spans'
      '</p>',
    );

    test('规范化（大小写 / 下划线）后精确匹配优先', () {
      final ttml = withTranslations(
        '<span ttm:role="x-translation" xml:lang="en">英文</span>'
        '<span ttm:role="x-translation" xml:lang="zh_CN">简体</span>',
      );
      final g = parseTtmlLyrics(ttml, preferredLang: 'zh-CN').single;
      expect(g.translation, '简体');
    });

    test('无精确匹配时按基语言（- 前）匹配', () {
      final ttml = withTranslations(
        '<span ttm:role="x-translation" xml:lang="en">英文</span>'
        '<span ttm:role="x-translation" xml:lang="zh-TW">繁體</span>',
      );
      final g = parseTtmlLyrics(ttml, preferredLang: 'zh-CN').single;
      expect(g.translation, '繁體');
    });

    test('候选全无语言标签时取第一个', () {
      final ttml = withTranslations(
        '<span ttm:role="x-translation">第一</span>'
        '<span ttm:role="x-translation">第二</span>',
      );
      final g = parseTtmlLyrics(ttml).single;
      expect(g.translation, '第一');
    });

    test('有语言标签但都不匹配 → 无译文', () {
      final ttml = withTranslations(
        '<span ttm:role="x-translation" xml:lang="en">英文</span>'
        '<span ttm:role="x-translation" xml:lang="fr">法文</span>',
      );
      final g = parseTtmlLyrics(ttml, preferredLang: 'zh-CN').single;
      expect(g.translation, isNull);
    });

    test('lang（无 xml: 前缀）同样生效', () {
      final ttml = withTranslations(
        '<span ttm:role="x-translation" lang="ja">日本語</span>',
      );
      final g = parseTtmlLyrics(ttml, preferredLang: 'ja').single;
      expect(g.translation, '日本語');
    });
  });

  group('音译 / 背景人声', () {
    test('x-roman 取第一个', () {
      final ttml = wrap(
        '<p begin="00:01.000" end="00:02.000">'
        '<span begin="00:01.000" end="00:02.000">你好</span>'
        '<span ttm:role="x-roman">ni hao</span>'
        '<span ttm:role="x-roman">ni hao 2</span>'
        '</p>',
      );
      final g = parseTtmlLyrics(ttml).single;
      expect(g.romaji, 'ni hao');
    });

    test('x-bg 递归解析并紧跟主行，首尾圆括号剥离', () {
      final ttml = wrap(
        '<p begin="00:01.000" end="00:03.000">'
        '<span begin="00:01.000" end="00:02.000">主歌</span>'
        '<span ttm:role="x-bg">'
        '<span begin="00:01.000" end="00:01.200">（</span>'
        '<span begin="00:01.200" end="00:02.500">和声</span>'
        '<span begin="00:02.500" end="00:02.800">）</span>'
        '</span>'
        '</p>',
      );
      final groups = parseTtmlLyrics(ttml);
      expect(groups.length, 2);
      expect(groups[0].isBG, isFalse);
      expect(groups[0].original.text, '主歌');
      expect(groups[1].isBG, isTrue);
      expect(groups[1].original.text, '和声');
      // 背景行自身时间由内部计时词推断。
      expect(groups[1].original.timeMs, 1000);
      expect(groups[1].endMs, 2800);
      expect(joinedFragments(groups[1]), '和声');
    });

    test('背景行可含自己的译文', () {
      final ttml = wrap(
        '<p begin="00:01.000" end="00:03.000">'
        '<span begin="00:01.000" end="00:02.000">主歌</span>'
        '<span ttm:role="x-bg">'
        '<span begin="00:01.000" end="00:02.000">和声</span>'
        '<span ttm:role="x-translation" xml:lang="zh-CN">合声译</span>'
        '</span>'
        '</p>',
      );
      final groups = parseTtmlLyrics(ttml);
      expect(groups[1].isBG, isTrue);
      expect(groups[1].translation, '合声译');
    });
  });

  group('文本 / 片段不变量', () {
    test('未计时文本节点用行起止兜底，且拼接等于原文', () {
      final ttml = wrap(
        '<p begin="00:01.000" end="00:03.000">'
        '<span begin="00:01.000" end="00:02.000">Hello</span> world'
        '</p>',
      );
      final g = parseTtmlLyrics(ttml).single;
      expect(g.original.text, 'Hello world');
      expect(joinedFragments(g), 'Hello world');
      expect(g.fragments!.length, 2);
      expect(g.fragments![0].startMs, 0);
      expect(g.fragments![0].durationMs, 1000);
      expect(g.fragments![1].startMs, 0);
      expect(g.fragments![1].durationMs, 2000);
    });

    test('计时 span 之间的空白保留为一个 " " 词', () {
      final ttml = wrap(
        '<p begin="00:01.000" end="00:03.000">'
        '<span begin="00:01.000" end="00:01.800">Re</span>'
        ' <span begin="00:02.000" end="00:03.000">So</span>'
        '</p>',
      );
      final g = parseTtmlLyrics(ttml).single;
      expect(g.original.text, 'Re So');
      expect(g.fragments!.map((f) => f.text).toList(), ['Re', ' ', 'So']);
      expect(joinedFragments(g), 'Re So');
      final space = g.fragments![1];
      expect(space.startMs, 800);
      expect(space.durationMs, 200);
    });

    test('无计时 span 的行 fragments 为 null', () {
      final ttml = wrap('<p begin="00:01.000" end="00:02.000">纯文本行</p>');
      final g = parseTtmlLyrics(ttml).single;
      expect(g.original.text, '纯文本行');
      expect(g.original.timeMs, 1000);
      expect(g.fragments, isNull);
    });

    test('实体解码与 CDATA', () {
      final ttml = wrap(
        '<p begin="00:01.000" end="00:02.000">'
        'A &amp; B &#20320;&#x597D; <![CDATA[<raw>]]>'
        '</p>',
      );
      final g = parseTtmlLyrics(ttml).single;
      expect(g.original.text, 'A & B 你好 <raw>');
    });
  });

  group('行时间推断', () {
    test('缺 begin / end 时取计时词最小起 / 最大止', () {
      final ttml = wrap(
        '<p>'
        '<span begin="00:05.000" end="00:05.500">A</span>'
        '<span begin="00:05.500" end="00:07.000">B</span>'
        '</p>',
      );
      final g = parseTtmlLyrics(ttml).single;
      expect(g.original.timeMs, 5000);
      expect(g.endMs, 7000);
      expect(g.fragments!.first.startMs, 0);
      expect(g.fragments!.first.durationMs, 500);
      expect(g.fragments![1].startMs, 500);
      expect(g.fragments![1].durationMs, 1500);
    });
  });

  group('对唱声部（ttm:agent，对齐 SPlayer-Next）', () {
    test('主唱个人 agent 不算对唱，其余个人 agent 标为对唱，背景子行继承', () {
      final ttml = wrap(
        '<p begin="00:01.000" end="00:02.000" ttm:agent="v1">'
        '<span begin="00:01.000" end="00:02.000">男声</span>'
        '<span ttm:role="x-bg">'
        '<span begin="00:01.000" end="00:02.000">和声</span>'
        '</span></p>'
        '<p begin="00:02.000" end="00:03.000" ttm:agent="v2">'
        '<span begin="00:02.000" end="00:03.000">女声</span></p>'
        '<p begin="00:03.000" end="00:04.000" ttm:agent="v2">'
        '<span begin="00:03.000" end="00:04.000">女声再唱</span>'
        '<span ttm:role="x-bg">'
        '<span begin="00:03.000" end="00:04.000">女声和声</span>'
        '</span></p>',
      );
      final groups = parseTtmlLyrics(ttml);
      expect(groups, hasLength(5));
      expect(groups[0].isDuet, isFalse, reason: 'v1 是缺省主唱');
      expect(groups[1].isDuet, isFalse, reason: '背景人声继承主行非对唱');
      expect(groups[1].isBG, isTrue);
      expect(groups[2].isDuet, isTrue, reason: 'v2 非主唱个人 agent');
      expect(groups[3].isDuet, isTrue);
      expect(groups[4].isDuet, isTrue, reason: '背景人声继承主行对唱');
      expect(groups[4].isBG, isTrue);
    });

    test('主唱取 metadata 中第一个 type=person；group 与多 agent 齐唱不算对唱', () {
      final ttml =
          '<tt xmlns="http://www.w3.org/ns/ttml" '
          'xmlns:ttm="http://www.w3.org/ns/ttml#metadata">'
          '<head><metadata>'
          '<ttm:agent type="group" xml:id="g1"/>'
          '<ttm:agent type="person" xml:id="a"/>'
          '<ttm:agent type="person" xml:id="b"/>'
          '</metadata></head><body><div>'
          '<p begin="00:01.000" end="00:02.000" ttm:agent="a">主</p>'
          '<p begin="00:02.000" end="00:03.000" ttm:agent="b">对</p>'
          '<p begin="00:03.000" end="00:04.000" ttm:agent="a b">合</p>'
          '<p begin="00:04.000" end="00:05.000" ttm:agent="g1">齐</p>'
          '<p begin="00:05.000" end="00:06.000">白</p>'
          '</div></body></tt>';
      final groups = parseTtmlLyrics(ttml);
      expect(groups, hasLength(5));
      expect(groups[0].isDuet, isFalse);
      expect(groups[1].isDuet, isTrue);
      expect(groups[2].isDuet, isFalse, reason: '多 agent 齐唱不算对唱');
      expect(groups[3].isDuet, isFalse, reason: 'type=group 不算对唱');
      expect(groups[4].isDuet, isFalse, reason: '无 agent 不算对唱');
    });

    test('背景 span 可显式覆盖继承的对唱标记', () {
      final ttml = wrap(
        '<p begin="00:01.000" end="00:02.000" ttm:agent="v2">'
        '<span begin="00:01.000" end="00:02.000">主</span>'
        '<span ttm:role="x-bg" ttm:agent="v1">'
        '<span begin="00:01.000" end="00:02.000">和</span>'
        '</span></p>',
      );
      final groups = parseTtmlLyrics(ttml);
      expect(groups[0].isDuet, isTrue);
      expect(groups[1].isDuet, isFalse);
    });

    test('完整多 agent 模型：agentId / type / 轨道，多人交替，group 与齐唱居中', () {
      const ttml =
          '<tt xmlns="http://www.w3.org/ns/ttml" '
          'xmlns:ttm="http://www.w3.org/ns/ttml#metadata">'
          '<head><metadata>'
          '<ttm:agent type="person" xml:id="v1">'
          '<ttm:name type="full">甲</ttm:name></ttm:agent>'
          '<ttm:agent type="other" xml:id="v2">'
          '<ttm:name type="full">乙</ttm:name></ttm:agent>'
          '<ttm:agent type="person" xml:id="v3">'
          '<ttm:name type="full">丙</ttm:name></ttm:agent>'
          '<ttm:agent type="group" xml:id="v1000">'
          '<ttm:name type="full">合唱</ttm:name></ttm:agent>'
          '</metadata></head><body><div>'
          '<p begin="00:01.000" end="00:02.000" ttm:agent="v1">一'
          '<span ttm:role="x-bg">'
          '<span begin="00:01.000" end="00:02.000">和</span>'
          '</span></p>'
          '<p begin="00:02.000" end="00:03.000" ttm:agent="v2">二</p>'
          '<p begin="00:03.000" end="00:04.000" ttm:agent="v3">三</p>'
          '<p begin="00:04.000" end="00:05.000" ttm:agent="v1 v2">齐</p>'
          '<p begin="00:05.000" end="00:06.000" ttm:agent="v1000">合</p>'
          '<p begin="00:06.000" end="00:07.000">白</p>'
          '</div></body></tt>';
      final doc = parseTtmlDocument(ttml);
      final g = doc.groups;
      expect(g, hasLength(7));
      expect(doc.agents['v1']!.name, '甲');
      expect(doc.agents['v2']!.type, LyricAgentType.other);
      expect(doc.agents['v3']!.name, '丙');
      expect(doc.agents['v1000']!.type, LyricAgentType.group);
      expect(doc.agents['v1000']!.name, '合唱');

      expect(g[0].vocalSide, LyricVocalSide.left);
      expect(g[0].agentId, 'v1');
      expect(g[0].agentType, LyricAgentType.person);
      expect(g[1].isBG, isTrue);
      expect(g[1].vocalSide, LyricVocalSide.left);
      expect(g[1].agentId, 'v1');
      expect(g[1].agentType, LyricAgentType.person);
      expect(g[2].vocalSide, LyricVocalSide.right);
      expect(g[2].agentType, LyricAgentType.other);
      expect(g[3].vocalSide, LyricVocalSide.left, reason: '第 3 个个人声部左右交替回左');
      expect(g[3].agentId, 'v3');
      expect(g[4].vocalSide, LyricVocalSide.center);
      expect(g[4].agentType, LyricAgentType.group);
      expect(g[4].agentId, 'v1 v2');
      expect(g[5].vocalSide, LyricVocalSide.center);
      expect(g[5].agentType, LyricAgentType.group);
      expect(g[5].agentId, 'v1000');
      expect(g[6].vocalSide, isNull);
      expect(g[6].agentId, isNull);
      expect(g[6].agentType, isNull);
    });

    test('祖先 div 的 ttm:agent 继承到 p；span 级 agent 覆盖行', () {
      const ttml =
          '<tt xmlns="http://www.w3.org/ns/ttml" '
          'xmlns:ttm="http://www.w3.org/ns/ttml#metadata">'
          '<head><metadata>'
          '<ttm:agent type="person" xml:id="v1"/>'
          '<ttm:agent type="person" xml:id="v2"/>'
          '</metadata></head><body>'
          '<div ttm:agent="v2">'
          '<p begin="00:01.000" end="00:02.000">右声</p>'
          '</div>'
          '<div ttm:agent="v1">'
          '<p begin="00:02.000" end="00:04.000">'
          '<span begin="00:02.000" end="00:03.000" ttm:agent="v2">乙</span>'
          '<span begin="00:03.000" end="00:04.000">甲</span>'
          '</p>'
          '</div>'
          '</body></tt>';
      final groups = parseTtmlLyrics(ttml);
      expect(groups, hasLength(2));
      expect(groups[0].original.text, '右声');
      expect(groups[0].vocalSide, LyricVocalSide.right);
      expect(groups[0].agentId, 'v2');
      final mixed = groups[1];
      expect(mixed.original.text, '乙甲');
      expect(mixed.original.timeMs, 2000);
      expect(mixed.endMs, 4000);
      expect(mixed.vocalSide, LyricVocalSide.left, reason: '行继承 div 的 v1');
      expect(mixed.hasMixedFragmentSides, isTrue);
      expect(mixed.fragments, hasLength(2));
      expect(mixed.fragments![0].text, '乙');
      expect(mixed.fragments![0].vocalSide, LyricVocalSide.right);
      expect(mixed.fragments![0].agentId, 'v2');
      expect(mixed.fragments![0].startMs, 0);
      expect(mixed.fragments![1].text, '甲');
      expect(mixed.fragments![1].vocalSide, LyricVocalSide.left);
      expect(mixed.fragments![1].agentId, 'v1');
      expect(mixed.fragments![1].startMs, 1000);
    });

    test('词级 agent 切换保留为单行混排片段；同声部 span 仍单行逐字', () {
      const mixed =
          '<tt xmlns="http://www.w3.org/ns/ttml" '
          'xmlns:ttm="http://www.w3.org/ns/ttml#metadata">'
          '<head><metadata>'
          '<ttm:agent type="person" xml:id="v1"/>'
          '<ttm:agent type="person" xml:id="v2"/>'
          '</metadata></head><body><div>'
          '<p begin="00:01.000" end="00:03.000">'
          '<span begin="00:01.000" end="00:02.000" ttm:agent="v1">甲说</span>'
          '<span begin="00:02.000" end="00:03.000" ttm:agent="v2">乙接</span>'
          '</p></div></body></tt>';
      final mixedGroups = parseTtmlLyrics(mixed);
      expect(mixedGroups, hasLength(1));
      final g = mixedGroups.single;
      expect(g.original.text, '甲说乙接');
      expect(g.original.timeMs, 1000);
      expect(g.endMs, 3000);
      expect(g.hasMixedFragmentSides, isTrue);
      expect(g.fragments, hasLength(2));
      expect(joinedFragments(g), '甲说乙接');
      expect(g.fragments![0].text, '甲说');
      expect(g.fragments![0].startMs, 0);
      expect(g.fragments![0].durationMs, 1000);
      expect(g.fragments![0].vocalSide, LyricVocalSide.left);
      expect(g.fragments![0].agentId, 'v1');
      expect(g.fragments![1].text, '乙接');
      expect(g.fragments![1].startMs, 1000);
      expect(g.fragments![1].durationMs, 1000);
      expect(g.fragments![1].vocalSide, LyricVocalSide.right);
      expect(g.fragments![1].agentId, 'v2');

      const same =
          '<tt xmlns="http://www.w3.org/ns/ttml" '
          'xmlns:ttm="http://www.w3.org/ns/ttml#metadata">'
          '<head><metadata>'
          '<ttm:agent type="person" xml:id="v1"/>'
          '</metadata></head><body><div>'
          '<p begin="00:01.000" end="00:03.000">'
          '<span begin="00:01.000" end="00:02.000" ttm:agent="v1">一</span>'
          '<span begin="00:02.000" end="00:03.000" ttm:agent="v1">二</span>'
          '</p></div></body></tt>';
      final sameGroups = parseTtmlLyrics(same);
      expect(sameGroups, hasLength(1));
      expect(sameGroups.single.original.text, '一二');
      expect(sameGroups.single.agentId, 'v1');
      expect(sameGroups.single.fragments, hasLength(2));
      expect(sameGroups.single.fragments![1].startMs, 1000);
      expect(sameGroups.single.endMs, 3000);
    });

    test('amll:meta 元数据解析：重复键保序、metaValue 取首个非空', () {
      const ttml =
          '<tt xmlns="http://www.w3.org/ns/ttml" '
          'xmlns:amll="http://www.example.com/ns/amll">'
          '<head><metadata>'
          '<amll:meta key="musicName" value="春娇与志明"/>'
          '<amll:meta key="artists" value="欧阳耀莹"/>'
          '<amll:meta key="artists" value="街道办GDC"/>'
          '<amll:meta key="isrc" value="FR2X42133170"/>'
          '<amll:meta key="empty" value="  "/>'
          '</metadata></head><body><div>'
          '<p begin="00:01.000" end="00:02.000">行</p>'
          '</div></body></tt>';
      final doc = parseTtmlDocument(ttml);
      expect(doc.groups.single.original.text, '行');
      expect(doc.metaValue('musicName'), '春娇与志明');
      expect(doc.meta['artists'], ['欧阳耀莹', '街道办GDC']);
      expect(doc.metaValue('isrc'), 'FR2X42133170');
      expect(doc.metaValue('empty'), isNull);
      expect(doc.metaValue('missing'), isNull);
    });
  });

  group('容错 / 边界', () {
    test('非 TTML 输入返回空列表且不抛异常', () {
      expect(parseTtmlLyrics(''), isEmpty);
      expect(parseTtmlLyrics('not xml at all'), isEmpty);
      expect(
        parseTtmlLyrics('<html><body><p>no tt</p></body></html>'),
        isEmpty,
      );
    });

    test('无 <p> 的 TTML 返回空列表', () {
      expect(
        parseTtmlLyrics(
          '<tt xmlns="http://www.w3.org/ns/ttml"><body><div></div></body></tt>',
        ),
        isEmpty,
      );
    });

    test('注释 / 处理指令 / 自闭合标签可被跳过', () {
      final ttml =
          '<?xml version="1.0"?>'
          '<tt xmlns="http://www.w3.org/ns/ttml">'
          '<!-- a comment -->'
          '<head><metadata><amll:meta key="x" value="y"/></metadata></head>'
          '<body><div>'
          '<p begin="00:01.000" end="00:02.000">'
          '<span begin="00:01.000" end="00:02.000">行</span>'
          '</p>'
          '</div></body></tt>';
      final groups = parseTtmlLyrics(ttml);
      expect(groups.length, 1);
      expect(groups.single.original.text, '行');
    });

    test('preferredLang 不匹配但对端有基语言时仍能命中', () {
      final ttml = wrap(
        '<p begin="00:01.000" end="00:02.000">'
        '<span begin="00:01.000" end="00:02.000">x</span>'
        '<span ttm:role="x-translation" xml:lang="en-US">EN</span>'
        '</p>',
      );
      final g = parseTtmlLyrics(ttml, preferredLang: 'en-GB').single;
      expect(g.translation, 'EN');
    });
  });
}
