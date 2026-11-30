// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyric_line.dart';

/// YRC / KRC 字级标签：`<相对行首偏移,时长>`（逗号分隔）。
final RegExp _reYrcFrag = RegExp(r'<(\d+),(\d+)>([^<\r\n]*)');

/// ESLRC 字级标签：`<mm:ss(.xxx)>字`（尖括号内是时间，冒号分隔）。
final RegExp _reEslrcFrag = RegExp(
  r'<(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?>([^<]*)',
);

/// 解析一行原文为 0..n 个 [_LyricRow]（多时间戳 = 重复行；尾随和声另起背景行）。
///
/// 逐字来源按优先级：YRC/KRC（`<偏移,时长>`）→ ESLRC（`<mm:ss>字`）→
/// 增强 LRC（行内 `[mm:ss]字`）→ 普通整行。对齐 AMLL `parseLRC` 分支顺序。
List<_LyricRow> _parseRawLine(String raw) {
  // 行首连续时间标签 = 行时间（多标签 = 同一行重复多次）。
  final leads = <int>[];
  var textStart = 0;
  for (final m in _reLineTs.allMatches(raw)) {
    if (m.start != textStart) break;
    leads.add(_tsToMs(m));
    textStart = m.end;
  }
  if (leads.isEmpty) return const [];
  final rest = raw.substring(textStart);
  if (rest.trim().isEmpty) return const [];

  // 1) YRC / KRC：<偏移,时长>字（偏移相对行首）。
  if (_reYrcFrag.hasMatch(rest)) {
    final frags = <LyricFragment>[];
    for (final fm in _reYrcFrag.allMatches(rest)) {
      final t = fm.group(3)!;
      if (t.isEmpty) continue;
      frags.add(
        LyricFragment(
          text: t,
          startMs: int.parse(fm.group(1)!),
          durationMs: int.parse(fm.group(2)!),
        ),
      );
    }
    if (frags.isNotEmpty) {
      final text = frags.map((f) => f.text).join().trim();
      if (text.isNotEmpty) return _finalizeRows(leads, text, frags);
    }
  }

  // 2) ESLRC：<mm:ss(.xxx)>字（绝对时间）；末尾空标签 = 行结束时间。
  if (_reEslrcFrag.hasMatch(rest)) {
    final matches = _reEslrcFrag.allMatches(rest).toList();
    final words = <_Frag>[];
    for (final fm in matches) {
      final t = fm.group(4)!;
      if (t.isEmpty) continue;
      words.add(_Frag(t, startMs: _tsToMs(fm)));
    }
    int? endHint;
    if (matches.isNotEmpty && matches.last.group(4)!.isEmpty) {
      endHint = _tsToMs(matches.last);
    }
    final row = _wordRows(words, endHint: endHint);
    if (row != null) return row;
  }

  // 2.5) 标准 LRC 行头 + 行内 QRC 字级标记（部分服务端脏数据的形态）。
  final inline = _inlineQrc(rest, leads.first);
  if (inline != null) {
    final rows = _finalizeRows(leads, inline.text, inline.fragments);
    if (rows.isNotEmpty) return rows;
  }

  // 3) 增强 LRC：行内 [mm:ss]字[mm:ss]（至少两个标签且标签间有文本）。
  final enh = _enhancedWords(raw);
  if (enh != null) {
    final row = _wordRows(enh);
    if (row != null) return row;
  }

  // 4) 普通整行（剥掉可能残留的 YRC 标签）。
  return _finalizeRows(leads, rest.replaceAll(_reYrcFrag, '').trim(), null);
}

/// 由绝对时间词序列构造行（行时间取首词起始），并做背景人声处理。
List<_LyricRow>? _wordRows(List<_Frag> words, {int? endHint}) {
  if (words.isEmpty) return null;
  final lineTime = words.first.startMs ?? 0;
  final frags = <LyricFragment>[];
  for (var i = 0; i < words.length; i++) {
    final w = words[i];
    final start = (w.startMs ?? lineTime) - lineTime;
    int? dur;
    if (i + 1 < words.length && words[i + 1].startMs != null) {
      final d = words[i + 1].startMs! - (w.startMs ?? lineTime);
      if (d > 0) dur = d;
    }
    frags.add(
      LyricFragment(
        text: w.text,
        startMs: start < 0 ? 0 : start,
        durationMs: dur,
      ),
    );
  }
  final text = frags.map((f) => f.text).join().trim();
  if (text.isEmpty) return null;
  return _finalizeRows([lineTime], text, frags, endHint: endHint);
}

/// 统一收尾：整行背景人声剥括号 + 行内尾随和声拆分为背景子行 + 按时间戳展开。
List<_LyricRow> _finalizeRows(
  List<int> leads,
  String rawText,
  List<LyricFragment>? rawFrags, {
  int? endHint,
}) {
  var text = rawText;
  var fragments = rawFrags == null ? null : List.of(rawFrags);
  final bg = isBgText(text);

  // 行内尾随和声「主歌词（和声）」→ 单独背景子行（整行括号包裹除外）。
  String? subText;
  List<LyricFragment>? subFrags;
  if (bg) {
    if (fragments == null || fragments.isEmpty) {
      text = text.substring(1, text.length - 1).trim();
    } else {
      trimBgParentheses(fragments);
      text = fragments.map((f) => f.text).join().trim();
    }
    if (text.isEmpty) return const [];
  } else {
    final split = _splitTrailingBg(text, fragments);
    if (split != null) {
      text = split.mainText;
      fragments = split.mainFrags;
      subText = split.bgText;
      subFrags = split.bgFrags;
    }
  }

  final rows = <_LyricRow>[];
  for (final t in leads) {
    rows.add(
      _LyricRow(
        timeMs: t,
        text: text,
        fragments: fragments == null ? null : List.of(fragments),
        isBg: bg,
        endHint: endHint,
      ),
    );
    if (subText != null) {
      final offset = (subFrags != null && subFrags.isNotEmpty)
          ? subFrags.first.startMs
          : 0;
      rows.add(
        _LyricRow(
          timeMs: t + offset,
          text: subText,
          fragments: subFrags == null ? null : _rebaseFrags(subFrags, offset),
          isBg: true,
        ),
      );
    }
  }
  return rows;
}

/// 逐字片段整体平移（背景子行相对主行时间的偏移）。
List<LyricFragment> _rebaseFrags(List<LyricFragment> frags, int offset) => [
  for (final f in frags)
    LyricFragment(
      text: f.text,
      startMs: f.startMs - offset,
      durationMs: f.durationMs,
    ),
];

/// 行内尾随和声拆分结果。
typedef _BgSplit = ({
  String mainText,
  List<LyricFragment>? mainFrags,
  String bgText,
  List<LyricFragment>? bgFrags,
});

/// 把「主歌词（和声）」拆成主行 + 尾随背景段（对齐 AMLL `splitTrailingBackground`）。
///
/// 仅当行尾以 `)`/`）` 收尾、能找到前置开括号、且开括号前仍有主歌词时拆分；
/// 日文注音「漢字（かんじ）」不拆（汉字后的假名注音）。
_BgSplit? _splitTrailingBg(String text, List<LyricFragment>? frags) {
  if (frags != null && frags.isNotEmpty) return _splitTrailingFrags(frags);
  return _splitTrailingPlain(text);
}

_BgSplit? _splitTrailingPlain(String text) {
  final t = text.trimRight();
  if (t.length < 3) return null;
  if (!_isCloseParen(t.codeUnitAt(t.length - 1))) return null;
  var open = -1;
  for (var k = t.length - 2; k >= 1; k--) {
    if (_isOpenParen(t.codeUnitAt(k))) {
      open = k;
      break;
    }
  }
  if (open <= 0) return null;
  final mainText = t.substring(0, open).trimRight();
  final bgText = t.substring(open + 1, t.length - 1).trim();
  if (mainText.isEmpty || bgText.isEmpty) return null;
  if (_isRubyTail(mainText, bgText)) return null;
  return (mainText: mainText, mainFrags: null, bgText: bgText, bgFrags: null);
}

_BgSplit? _splitTrailingFrags(List<LyricFragment> frags) {
  final joined = frags.map((f) => f.text).join();
  final trimmed = joined.trimRight();
  if (trimmed.length < 3) return null;
  if (!_isCloseParen(trimmed.codeUnitAt(trimmed.length - 1))) return null;
  // 从第 2 个片段起找「以开括号开头」的片段作为背景段起点（需保留主歌词）。
  var bi = -1;
  for (var i = 1; i < frags.length; i++) {
    final lead = frags[i].text.length - frags[i].text.trimLeft().length;
    final s = frags[i].text.substring(lead);
    if (s.isNotEmpty && _isOpenParen(s.codeUnitAt(0))) {
      bi = i;
      break;
    }
  }
  if (bi <= 0) return null;

  final mainFrags = [for (var i = 0; i < bi; i++) frags[i]];
  final bgFrags = [for (var i = bi; i < frags.length; i++) frags[i]];

  // 剥掉背景段首片段的「前导空白 + 一个开括号」。
  final f0 = bgFrags.first;
  final lead = f0.text.length - f0.text.trimLeft().length;
  var t0 = f0.text.substring(lead);
  if (t0.isNotEmpty && _isOpenParen(t0.codeUnitAt(0))) t0 = t0.substring(1);
  bgFrags[0] = LyricFragment(
    text: t0,
    startMs: f0.startMs,
    durationMs: f0.durationMs,
  );
  // 剥掉背景段末片段的「一个闭括号 + 尾随空白」。
  final li = bgFrags.length - 1;
  final fl = bgFrags[li];
  var tl = fl.text.trimRight();
  if (tl.isNotEmpty && _isCloseParen(tl.codeUnitAt(tl.length - 1))) {
    tl = tl.substring(0, tl.length - 1);
  }
  bgFrags[li] = LyricFragment(
    text: tl,
    startMs: fl.startMs,
    durationMs: fl.durationMs,
  );
  bgFrags.removeWhere((f) => f.text.isEmpty);
  if (bgFrags.isEmpty) return null;

  final mainText = mainFrags.map((f) => f.text).join().trim();
  final bgText = bgFrags.map((f) => f.text).join().trim();
  if (mainText.isEmpty || bgText.isEmpty) return null;
  if (_isRubyTail(mainText, bgText)) return null;
  return (
    mainText: mainText,
    mainFrags: mainFrags,
    bgText: bgText,
    bgFrags: bgFrags,
  );
}
