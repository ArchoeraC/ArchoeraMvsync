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
}) {
  final pieces = <_Piece>[];
  final backgrounds = <_ParsedLine>[];
  final translations = <_Translation>[];
  String? romaji;
  var hasTimedWords = false;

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
          pieces.add(_Piece(' '));
        }
      } else {
        // 非空文本节点 = 未计时片段（用行起止兜底）。
        pieces.add(_Piece(t));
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
      backgrounds.add(_parseLineNode(c, preferredLang, isBg: true));
      continue;
    }

    final begin = _attrLocal(c, 'begin');
    final end = _attrLocal(c, 'end');
    final text = _spanText(c);
    if (begin != null && end != null) {
      // 计时词：两端齐全才算逐词。
      hasTimedWords = true;
      pieces.add(
        _Piece(text, beginMs: parseTtmlTime(begin), endMs: parseTtmlTime(end)),
      );
    } else {
      pieces.add(_Piece(text));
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
  );
}

int _clampNonNeg(int v) => v < 0 ? 0 : v;

// ---------------------------------------------------------------------------
// 结构 / 属性工具
// ---------------------------------------------------------------------------

/// 输入是否含 `<tt>` 根（快速短路，避免对纯文本做完整扫描）。
bool _hasTtRoot(String s) =>
    RegExp(r'<tt[\s>/]').firstMatch(s) != null ||
    s.trimLeft().startsWith('<tt') ||
    s.contains('<tt>');

/// 收集文档中所有 `<p>` 元素（文档顺序，不递归进 `<p>` 内部）。
void _collectParagraphs(_XmlNode node, List<_XmlNode> out) {
  for (final c in node.children) {
    if (!c.isElement) continue;
    if (_localName(c.name!) == 'p') {
      out.add(c);
    } else {
      _collectParagraphs(c, out);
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
