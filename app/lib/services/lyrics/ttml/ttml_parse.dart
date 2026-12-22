// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../ttml_parser.dart';

// ---------------------------------------------------------------------------
// 行解析
// ---------------------------------------------------------------------------

/// 把一个 `<p>`（或 `x-bg` 的 `<span>`）解析为 [_ParsedLine]。
///
/// 二者结构一致，区别仅在于 [isBg]（背景行需要剥首尾圆括号）。
_ParsedLine _parseLineNode(
  _XmlNode el,
  String preferredLang, {
  required bool isBg,
  required _AgentTable agents,
  _LineAgent inheritedAgent = _LineAgent.none,
}) {
  final pieces = <_Piece>[];
  final backgrounds = <_ParsedLine>[];
  final translations = <_Translation>[];
  String? romaji;
  var hasTimedWords = false;
  // 声部：行自身 ttm:agent 优先；未标注时继承祖先 <div>/<body> 或外层主行
  // （背景子行）的 agent。
  final ownRaw = _attrLocal(el, 'agent')?.trim() ?? '';
  var lineAgent = ownRaw.isNotEmpty
      ? _resolveAgent(ownRaw, agents)
      : inheritedAgent;

  final children = el.children;
  // 预处理：最后一个计时 span 的下标，用于丢弃行尾空白。
  var lastTimed = -1;
  for (var i = 0; i < children.length; i++) {
    if (_isTimedSpan(children[i])) lastTimed = i;
  }

  for (var i = 0; i < children.length; i++) {
    final c = children[i];
    if (c.isText) {
      final t = c.text ?? '';
      if (t.trim().isEmpty) {
        // 仅保留两段计时 span 之间的空白（首尾空白丢弃），折叠为一个空格。
        if (t.isNotEmpty && pieces.isNotEmpty && i < lastTimed) {
          pieces.add(_Piece(' ', agent: lineAgent));
        }
      } else {
        // 非空文本节点 = 未计时片段（用行起止兜底）。
        pieces.add(_Piece(t, agent: lineAgent));
      }
      continue;
    }
    if (!c.isElement) continue;
    if (_localName(c.name!) != 'span') continue;

    final role = _attrLocal(c, 'role');
    if (role == 'x-translation') {
      final text = _spanText(c).trim();
      if (text.isNotEmpty) {
        translations.add(_Translation(text, _attrLocal(c, 'lang')));
      }
      continue;
    }
    if (role == 'x-roman') {
      final text = _spanText(c).trim();
      romaji ??= text.isEmpty ? null : text;
      continue;
    }
    if (role == 'x-bg') {
      backgrounds.add(
        _parseLineNode(
          c,
          preferredLang,
          isBg: true,
          agents: agents,
          inheritedAgent: lineAgent,
        ),
      );
      continue;
    }

    final begin = _attrLocal(c, 'begin');
    final end = _attrLocal(c, 'end');
    final text = _spanText(c);
    // 词级换人：span 上的 ttm:agent 优先于行 / 祖先 agent。
    final spanRaw = _attrLocal(c, 'agent')?.trim() ?? '';
    final pieceAgent = spanRaw.isNotEmpty
        ? _resolveAgent(spanRaw, agents)
        : lineAgent;
    if (begin != null && end != null) {
      // 计时词：两端齐全才算逐词。
      hasTimedWords = true;
      pieces.add(
        _Piece(
          text,
          beginMs: parseTtmlTime(begin),
          endMs: parseTtmlTime(end),
          agent: pieceAgent,
        ),
      );
    } else {
      pieces.add(_Piece(text, agent: pieceAgent));
    }
  }

  // 行时间：属性优先；缺失则用计时词的最小起 / 最大止推断。
  final attrBegin = _attrLocal(el, 'begin');
  final attrEnd = _attrLocal(el, 'end');
  var minStart = -1;
  var maxEnd = -1;
  for (final p in pieces) {
    if (!p.timed) continue;
    if (minStart < 0 || p.beginMs! < minStart) minStart = p.beginMs!;
    if (maxEnd < 0 || p.endMs! > maxEnd) maxEnd = p.endMs!;
  }
  final beginMs = attrBegin != null
      ? parseTtmlTime(attrBegin)
      : (minStart >= 0 ? minStart : 0);
  final endMs = attrEnd != null
      ? parseTtmlTime(attrEnd)
      : (maxEnd >= 0 ? maxEnd : beginMs);

  // 补齐未计时片段：空白取相邻计时词边界，实义文本用行起止兜底。
  for (var i = 0; i < pieces.length; i++) {
    final p = pieces[i];
    if (p.timed) continue;
    if (p.text.trim().isEmpty) {
      var start = beginMs;
      for (var k = i - 1; k >= 0; k--) {
        final q = pieces[k];
        if (q.endMs != null) {
          start = q.endMs!;
          break;
        }
      }
      var end = endMs;
      for (var k = i + 1; k < pieces.length; k++) {
        final q = pieces[k];
        if (q.beginMs != null) {
          end = q.beginMs!;
          break;
        }
      }
      p.beginMs = start;
      p.endMs = end < start ? start : end;
    } else {
      p.beginMs = beginMs;
      p.endMs = endMs;
    }
  }

  // 行自身 / 祖先未标 agent，但词级 span 标了：沿用首个带声部片段的
  // agent；若一行内出现多个不同 agent，调用方会按片段拆成多行。
  if (!lineAgent.hasId) {
    for (final p in pieces) {
      if (p.text.trim().isEmpty || !p.agent.hasId) continue;
      lineAgent = p.agent;
      break;
    }
    if (lineAgent.hasId) {
      for (final p in pieces) {
        if (!p.agent.hasId) p.agent = lineAgent;
      }
    }
  }

  // 背景行：剥掉最外层的一对圆括号（半角 / 全角）。
  if (isBg) _stripBgParentheses(pieces);

  final text = pieces.map((p) => p.text).join().trim();
  return _ParsedLine(
    beginMs: beginMs,
    endMs: endMs,
    text: text,
    pieces: pieces,
    hasTimedWords: hasTimedWords,
    isBg: isBg,
    translation: _pickTranslation(translations, preferredLang),
    romaji: romaji,
    backgrounds: backgrounds,
    agentId: lineAgent.id,
    agentType: lineAgent.type,
    vocalSide: lineAgent.side,
  );
}

/// 组装 [LyricGroup]：仅当存在计时词时给出 `fragments`。
///
/// [translation] / [romaji] 用于覆盖归属判定结果（同一时间戳多段落时由
/// [classifySameTimeLyricLines] 选出原文与译文 / 音译）。
LyricGroup _toGroup(_ParsedLine line, {String? translation, String? romaji}) {
  List<LyricFragment>? fragments;
  if (line.hasTimedWords) {
    fragments = [
      for (final p in line.pieces)
        LyricFragment(
          text: p.text,
          startMs: _clampNonNeg((p.beginMs ?? line.beginMs) - line.beginMs),
          durationMs: _clampNonNeg(
            (p.endMs ?? p.beginMs ?? line.beginMs) -
                (p.beginMs ?? line.beginMs),
          ),
          agentId: p.agent.id,
          agentType: p.agent.type,
          vocalSide: p.agent.side,
        ),
    ];
  }
  return LyricGroup(
    original: LyricLine(timeMs: line.beginMs, text: line.text),
    translation: translation ?? line.translation,
    romaji: romaji ?? line.romaji,
    fragments: fragments,
    endMs: line.endMs,
    isBG: line.isBg,
    agentId: line.agentId,
    agentType: line.agentType,
    vocalSide: line.vocalSide,
  );
}

int _clampNonNeg(int v) => v < 0 ? 0 : v;

// ---------------------------------------------------------------------------
// 结构 / 属性工具
// ---------------------------------------------------------------------------

/// 演唱者表：id → 声明（文档顺序），保留 Apple TTML 的 person / group /
/// other 类型与 `ttm:name`。
class _AgentTable {
  _AgentTable(this.infos);

  final Map<String, LyricAgentInfo> infos;

  /// 非 group 的声部 id（声明顺序）；用于按 agent 顺序交替分轨
  /// （v1 左、v2 右、v3 左……）。
  List<String> get soloIds => [
    for (final e in infos.entries)
      if (e.value.type != LyricAgentType.group) e.key,
  ];

  /// 主声部：第一个 `type="person"`（缺省 `v1`，兼容未声明 agents 的 TTML）。
  String get mainAgent {
    for (final e in infos.entries) {
      if (e.value.type == LyricAgentType.person) return e.key;
    }
    return 'v1';
  }
}

/// 收集 `<ttm:agent>` 声明：建立 id→[LyricAgentInfo]（含类型与 full name）。
_AgentTable _collectAgents(_XmlNode root) {
  final infos = <String, LyricAgentInfo>{};
  void walk(_XmlNode node) {
    for (final c in node.children) {
      if (!c.isElement) continue;
      if (_localName(c.name!) == 'agent') {
        final id = _attrLocal(c, 'id')?.trim();
        if (id == null || id.isEmpty) continue;
        final rawType = (_attrLocal(c, 'type') ?? '').trim().toLowerCase();
        final type = switch (rawType) {
          'person' => LyricAgentType.person,
          'group' => LyricAgentType.group,
          'other' => LyricAgentType.other,
          _ => LyricAgentType.unknown,
        };
        String? name;
        for (final child in c.children) {
          if (!child.isElement) continue;
          if (_localName(child.name!) != 'name') continue;
          final nType = (_attrLocal(child, 'type') ?? '').trim().toLowerCase();
          final text = _spanText(child).trim();
          if (text.isEmpty) continue;
          if (nType == 'full' || name == null) {
            name = text;
            if (nType == 'full') break;
          }
        }
        infos[id] = LyricAgentInfo(id: id, type: type, name: name);
      }
      walk(c);
    }
  }

  walk(root);
  return _AgentTable(infos);
}

/// 收集 `<amll:meta key value>` 元数据（保持键出现顺序与值列表）。
Map<String, List<String>> _collectMeta(_XmlNode root) {
  final out = <String, List<String>>{};
  void walk(_XmlNode node) {
    for (final c in node.children) {
      if (!c.isElement) continue;
      if (_localName(c.name!) == 'meta') {
        final key = _attrLocal(c, 'key')?.trim();
        final value = _attrLocal(c, 'value')?.trim();
        if (key != null && key.isNotEmpty && value != null) {
          out.putIfAbsent(key, () => []).add(value);
        }
      }
      walk(c);
    }
  }

  walk(root);
  return out;
}

/// 解析原始 `ttm:agent` 属性为行 / 片段声部。
_LineAgent _resolveAgent(String raw, _AgentTable table) {
  final norm = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (norm.isEmpty) return _LineAgent.none;
  return _LineAgent(
    norm,
    _agentTypeOfRaw(norm, table),
    _sideForAgent(norm, table),
  );
}

/// 单个 agent id 的声明类型；未声明按 unknown 处理（`v1000` 是 Apple /
/// AMLL 生态的合唱约定 id，即使未声明也按 group 处理）。
LyricAgentType _agentTypeOf(String id, _AgentTable table) {
  final declared = table.infos[id]?.type;
  if (declared != null) return declared;
  return id == 'v1000' ? LyricAgentType.group : LyricAgentType.unknown;
}

/// 原始 `ttm:agent` 值的声明类型：多 id（齐唱）或 group 声明 → group。
LyricAgentType _agentTypeOfRaw(String raw, _AgentTable table) {
  final parts = raw.trim().split(RegExp(r'\s+'));
  if (parts.length > 1) return LyricAgentType.group;
  return _agentTypeOf(parts.first, table);
}

/// 行声部 → 水平轨道（完整多 agent 模型）：
/// - 多 id 齐唱、`type="group"` → center（合唱居中，不参与左右分栏）；
/// - 非 group 的声明按文档顺序交替：第 1/3/… 个 → left，第 2/4/… 个 → right
///   （`v1` 左、`v2` 右与既有对唱一致，`v3` / `v4` 仍各有独立侧）；
/// - 未声明的单个 id：主声部（缺省 `v1`）→ left，其余 → right（兼容只标 v2）。
LyricVocalSide _sideForAgent(String raw, _AgentTable table) {
  final parts = raw
      .trim()
      .split(RegExp(r'\s+'))
      .where((s) => s.isNotEmpty)
      .toList();
  if (parts.isEmpty) return LyricVocalSide.center;
  if (parts.length > 1) return LyricVocalSide.center;
  final id = parts.single;
  if (_agentTypeOf(id, table) == LyricAgentType.group) {
    return LyricVocalSide.center;
  }
  final idx = table.soloIds.indexOf(id);
  if (idx >= 0) return idx.isOdd ? LyricVocalSide.right : LyricVocalSide.left;
  return id == table.mainAgent ? LyricVocalSide.left : LyricVocalSide.right;
}

/// 输入是否含 `<tt>` 根（快速短路，避免对纯文本做完整扫描）。
bool _hasTtRoot(String s) =>
    RegExp(r'<tt[\s>/]').firstMatch(s) != null ||
    s.trimLeft().startsWith('<tt') ||
    s.contains('<tt>');

/// 待解析 `<p>` 及其祖先元素（`<tt>` / `<body>` / `<div>`）继承下来的 agent。
class _ParagraphEntry {
  const _ParagraphEntry(this.node, this.inheritedRaw);
  final _XmlNode node;
  final String? inheritedRaw;
}

/// 收集文档中所有 `<p>` 元素（文档顺序，不递归进 `<p>` 内部），同时
/// 传递祖先元素上的 `ttm:agent`（Apple TTML 允许在 `<div>` 级声明声部）。
void _collectParagraphs(
  _XmlNode node,
  String? inheritedRaw,
  List<_ParagraphEntry> out,
) {
  for (final c in node.children) {
    if (!c.isElement) continue;
    final name = _localName(c.name!);
    final own = _attrLocal(c, 'agent')?.trim();
    final next = (own != null && own.isNotEmpty) ? own : inheritedRaw;
    if (name == 'p') {
      out.add(_ParagraphEntry(c, inheritedRaw));
    } else {
      _collectParagraphs(c, next, out);
    }
  }
}

/// 取带前缀名的本地名（`ttm:role` → `role`）。
String _localName(String qualified) {
  final i = qualified.lastIndexOf(':');
  return i < 0 ? qualified : qualified.substring(i + 1);
}

/// 命名空间容错的属性查找：先精确名，再按本地名匹配。
String? _attrLocal(_XmlNode node, String local) {
  final exact = node.attrs[local];
  if (exact != null) return exact;
  for (final e in node.attrs.entries) {
    if (_localName(e.key) == local) return e.value;
  }
  return null;
}

/// `<span begin end>` 且非译文 / 音译 / 背景角色 = 计时词。
bool _isTimedSpan(_XmlNode c) {
  if (!c.isElement || _localName(c.name!) != 'span') return false;
  final role = _attrLocal(c, 'role');
  if (role == 'x-bg' || role == 'x-translation' || role == 'x-roman') {
    return false;
  }
  return _attrLocal(c, 'begin') != null && _attrLocal(c, 'end') != null;
}
