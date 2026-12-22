// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// TTML 歌词解析（Apple Music / AMLL DB 风格）→ [LyricGroup]。
///
/// 零新增依赖：自带一个容错 XML 扫描器（Flutter SDK 无内置 XML 解析，
/// 也不为此引入 pub 包），只取所需结构，遇到未知标签 / 属性一律忽略。
///
/// 支持范围：
/// - 根 `<tt>` / `<body>` / `<div>` / `<p>` 结构；仅解析 `<p>` 行；
/// - 行属性 `begin` / `end`（TTML 时间），缺失时由行内计时 `<span>` 推断；
/// - `<span begin end>` 逐词（[LyricFragment]，时间为相对行首偏移）；
/// - `ttm:role="x-bg"` 背景人声行（递归按行解析，紧跟主行输出）；
/// - `ttm:role="x-translation"` / `x-roman` 译文与音译（译文按语言择优）；
/// - `ttm:agent` 演唱声部：保留每行的 agent id / 类型（person / group /
///   other）与水平轨道（left / right / center），多 agent 齐唱与 group
///   居中（见 [LyricGroup.agentId]、[LyricGroup.vocalSide]）；
/// - `amll:meta` 曲目元数据（isrc / ncmMusicId / qqMusicId / appleMusicId
///   等），由 [parseTtmlDocument] 一并返回，供跨源匹配与校验。
///
/// 属性名做命名空间容错：`ttm:role` / `role`、`xml:lang` / `lang` 均可。
///
/// 输出满足 [LyricGroup] 的既有约束：逐词 [LyricFragment.startMs] 为相对行首
/// 偏移；`fragments` 拼接文本等于行原文（否则渲染端应回退整行绘制）；背景行
/// 紧跟其主行；整表按 [LyricLine.timeMs] 升序。
library;

import 'lyric_line.dart';
import 'lyric_script.dart';

part 'ttml/ttml_models.dart';
part 'ttml/ttml_parse.dart';
part 'ttml/ttml_text.dart';
part 'ttml/ttml_xml.dart';

/// 解析 TTML 时间串为毫秒。
///
/// - `"1.234s"`（无冒号）→ `(1.234 * 1000).round()`；
/// - `"mm:ss[.fff]"` / `"hh:mm:ss[.fff]"`：小数部分右补零到 3 位后截断
///   （`.5` → 500ms，`.1234` → 123ms）；
/// - 空串或无法识别 → 0。
int parseTtmlTime(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return 0;
  if (!s.contains(':')) {
    // 无冒号：秒（可带 s 后缀）→ 毫秒四舍五入。
    final body = s.endsWith('s') || s.endsWith('S')
        ? s.substring(0, s.length - 1)
        : s;
    final n = double.tryParse(body);
    if (n == null) return 0;
    return (n * 1000).round();
  }
  final parts = s.split(':');
  // 末段 = 秒（可带小数），倒数第二段 = 分，倒数第三段 = 时。
  final secPart = parts.last;
  var seconds = 0;
  var millis = 0;
  final dot = secPart.indexOf('.');
  if (dot >= 0) {
    seconds = int.tryParse(secPart.substring(0, dot)) ?? 0;
    final frac = secPart.substring(dot + 1);
    // 右补零到 3 位后截断（TTML 小数位数不定）。
    final padded = frac.length >= 3
        ? frac.substring(0, 3)
        : frac.padRight(3, '0');
    millis = int.tryParse(padded) ?? 0;
  } else {
    seconds = int.tryParse(secPart) ?? 0;
  }
  final minutes = parts.length >= 2
      ? int.tryParse(parts[parts.length - 2]) ?? 0
      : 0;
  final hours = parts.length >= 3
      ? int.tryParse(parts[parts.length - 3]) ?? 0
      : 0;
  return ((hours * 3600) + (minutes * 60) + seconds) * 1000 + millis;
}

/// TTML `ttm:agent` 声明（id / 类型 / 可读名）。
class LyricAgentInfo {
  const LyricAgentInfo({required this.id, required this.type, this.name});

  final String id;
  final LyricAgentType type;
  final String? name;
}

/// 一份 TTML 文档的解析结果：歌词行 + agent 声明 + `amll:meta` 元数据。
class TtmlDocument {
  const TtmlDocument({
    required this.groups,
    this.agents = const {},
    this.meta = const {},
  });

  final List<LyricGroup> groups;

  /// agent id → 声明（文档顺序，保留 type 与 `ttm:name type="full"`）。
  final Map<String, LyricAgentInfo> agents;

  /// `amll:meta` key → 值列表（`artists` 等键可出现多次，保持原始顺序）。
  final Map<String, List<String>> meta;

  /// 取单值元数据（如 `isrc` / `ncmMusicId` / `qqMusicId`）的首个非空值。
  String? metaValue(String key) {
    final values = meta[key];
    if (values == null) return null;
    for (final v in values) {
      final t = v.trim();
      if (t.isNotEmpty) return t;
    }
    return null;
  }
}

/// 解析 TTML 歌词文本为按时间升序的歌词组。
///
/// - [preferredLang] 用于在同行的多个 `x-translation` 候选里择优；
/// - 输入不含 `<tt>` 根或解析失败时返回 `const []`（本函数不抛异常）。
List<LyricGroup> parseTtmlLyrics(
  String ttml, {
  String preferredLang = 'zh-CN',
}) => parseTtmlDocument(ttml, preferredLang: preferredLang).groups;

/// 解析完整 TTML 文档（歌词行 + agent 表 + `amll:meta` 元数据）。
TtmlDocument parseTtmlDocument(String ttml, {String preferredLang = 'zh-CN'}) {
  const empty = TtmlDocument(groups: []);
  if (ttml.isEmpty || !_hasTtRoot(ttml)) return empty;
  try {
    final top = _XmlScanner(ttml).parse();
    _XmlNode? root;
    for (final n in top) {
      if (n.isElement && _localName(n.name!) == 'tt') {
        root = n;
        break;
      }
    }
    if (root == null) return empty;

    // 演唱者表与 amll:meta 先解析（即使无 <p> 也保留元数据用于匹配校验）。
    final agents = _collectAgents(root);
    final meta = _collectMeta(root);
    final pEntries = <_ParagraphEntry>[];
    final rootAgentRaw = _attrLocal(root, 'agent')?.trim();
    _collectParagraphs(
      root,
      rootAgentRaw == null || rootAgentRaw.isEmpty ? null : rootAgentRaw,
      pEntries,
    );
    if (pEntries.isEmpty) {
      return TtmlDocument(groups: const [], agents: agents.infos, meta: meta);
    }

    // 段落级 role：Apple TTML 的译文 / 音译 / 背景人声偶尔直接挂在 <p> 上
    // （而非行内 <span>）。译文 / 音译先按时间收集，再挂到同一时间的正文行；
    // 背景行按普通行输出（渲染端按 isBG 区分字号）。
    final translationP = <int, String>{};
    final romajiP = <int, String>{};
    final parsed = <_ParsedLine>[];
    for (final entry in pEntries) {
      final p = entry.node;
      final role = _attrLocal(p, 'role');
      final inheritedAgent = entry.inheritedRaw == null
          ? _LineAgent.none
          : _resolveAgent(entry.inheritedRaw!, agents);
      final line = _parseLineNode(
        p,
        preferredLang,
        isBg: role == 'x-bg',
        agents: agents,
        inheritedAgent: inheritedAgent,
      );
      if (role == 'x-translation' || role == 'x-roman') {
        if (line.text.trim().isNotEmpty) {
          final bucket = role == 'x-translation' ? translationP : romajiP;
          bucket.putIfAbsent(line.beginMs, () => line.text);
        }
        continue;
      }
      // 只含 x-translation / x-roman 子 span 的 <p>：正文为空，但其译文 /
      // 音译仍要挂到同时间的正文行上。
      if (line.text.trim().isEmpty) {
        final trans = line.translation?.trim() ?? '';
        final roma = line.romaji?.trim() ?? '';
        if (trans.isNotEmpty) {
          translationP.putIfAbsent(line.beginMs, () => trans);
        }
        if (roma.isNotEmpty) romajiP.putIfAbsent(line.beginMs, () => roma);
        for (final bg in line.backgrounds) {
          parsed.add(bg);
        }
        continue;
      }
      parsed.add(line);
    }
    if (parsed.isEmpty) {
      return TtmlDocument(groups: const [], agents: agents.infos, meta: meta);
    }

    // 稳定排序：时间相同则保持文档顺序（Dart 的 List.sort 不保证稳定）。
    final order = List<int>.generate(parsed.length, (i) => i)
      ..sort((a, b) {
        final c = parsed[a].beginMs.compareTo(parsed[b].beginMs);
        return c != 0 ? c : a.compareTo(b);
      });

    final out = <LyricGroup>[];
    var i = 0;
    while (i < order.length) {
      final timeMs = parsed[order[i]].beginMs;
      var j = i;
      while (j < order.length && parsed[order[j]].beginMs == timeMs) {
        j++;
      }
      final mains = <_ParsedLine>[];
      final backgrounds = <_ParsedLine>[];
      for (var k = i; k < j; k++) {
        final line = parsed[order[k]];
        if (line.isBg) {
          backgrounds.add(line);
        } else {
          mains.add(line);
        }
      }
      if (mains.isNotEmpty) {
        // 同一时间戳多个 <p>（部分库把译文 / 音译写成独立段落）按文字脚本
        // 归位：含假名 / 谚文的行为原文，纯汉字行在有对照时判为译文。
        final resolved = classifySameTimeLyricLines(
          [for (final line in mains) line.text],
          providedTranslation: translationP[timeMs],
          providedRomaji: romajiP[timeMs],
        );
        final main = mains[resolved.originalIndex];
        out.add(
          _toGroup(
            main,
            translation: resolved.translation ?? main.translation,
            romaji: resolved.romaji ?? main.romaji,
          ),
        );
        // 背景人声行紧跟主行（不按时间轴单独排序）。
        for (final bg in main.backgrounds) {
          out.add(_toGroup(bg));
        }
        // 同一时刻的多句日 / 韩文原文（对唱等）按独立主行输出。
        for (final index in resolved.separateIndices) {
          out.add(_toGroup(mains[index]));
        }
      }
      // 段落级 x-bg：紧跟在同时间主行之后。
      for (final bg in backgrounds) {
        out.add(_toGroup(bg));
        for (final sub in bg.backgrounds) {
          out.add(_toGroup(sub));
        }
      }
      i = j;
    }
    return TtmlDocument(groups: out, agents: agents.infos, meta: meta);
  } catch (_) {
    // 容错优先：任何异常都退化为「无 TTML 歌词」，不打断播放链路。
    return empty;
  }
}
