// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyric_line.dart';

/// 行级时间标签（LRC / YRC / KRC / QRC 归一化后统一为 `[mm:ss(.xxx)]`）。
final RegExp _reLineTs = RegExp(r'\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]');

/// `[mm:ss(.xxx)]` 时间标签匹配 → 毫秒（毫秒段右补零到 3 位）。
int _tsToMs(Match m) {
  final min = int.parse(m.group(1)!);
  final sec = int.parse(m.group(2)!);
  final fracStr = m.group(3) ?? '';
  final frac = fracStr.isEmpty
      ? 0
      : int.parse(fracStr.padRight(3, '0').substring(0, 3));
  return min * 60000 + sec * 1000 + frac;
}

/// 毫秒 → `[m:ss.xxx]`（与 [parseLrc] 接受的 LRC 时间标签一致）。
String _fmtMsTag(int ms) {
  final safe = ms < 0 ? 0 : ms;
  final m = safe ~/ 60000;
  final s = (safe % 60000) ~/ 1000;
  final f = safe % 1000;
  return '[$m:${s.toString().padLeft(2, '0')}.${f.toString().padLeft(3, '0')}]';
}

/// 解析中的「词」：文本 + 绝对/相对起始。
class _Frag {
  _Frag(this.text, {this.startMs});
  final String text;
  final int? startMs;
}

/// 解析出的一行（主行或背景子行），逐字片段为相对本行 `timeMs` 的偏移。
class _LyricRow {
  _LyricRow({
    required this.timeMs,
    required this.text,
    this.fragments,
    this.isBg = false,
    this.endHint,
  });
  final int timeMs;
  String text;
  List<LyricFragment>? fragments;
  bool isBg;

  /// 行尾显式结束时间（如 ESLRC 末尾的 `<mm:ss>` 空标签）；null 表示按下一行推算。
  final int? endHint;
}

bool _isOpenParen(int c) => c == 0x28 || c == 0xFF08; // ( （
bool _isCloseParen(int c) => c == 0x29 || c == 0xFF09; // ) ）

/// 是否为日文汉字后的假名注音：前字为汉字且括号内仅假名 / 长音符 / 空白。
bool _isRubyTail(String mainText, String inner) {
  if (mainText.isEmpty || inner.isEmpty) return false;
  if (!_isHan(mainText.runes.last)) return false;
  for (final r in inner.runes) {
    if (r == 0x20 || r == 0x09 || r == 0x30FC) continue;
    if ((r >= 0x3040 && r <= 0x30FF) || (r >= 0x31F0 && r <= 0x31FF)) continue;
    return false;
  }
  return true;
}

bool _isHan(int r) =>
    (r >= 0x4E00 && r <= 0x9FFF) ||
    (r >= 0x3400 && r <= 0x4DBF) ||
    (r >= 0xF900 && r <= 0xFAFF);

/// 整行是否被圆括号包裹（半角 `()` 或全角 `（）`）——背景人声判定，
/// 对齐 AMLL `isBackgroundVocalText` / `checkIsBG`。
bool isBgText(String text) {
  if (text.length < 2) return false;
  final a = text.codeUnitAt(0);
  final b = text.codeUnitAt(text.length - 1);
  final open = a == 0x28 || a == 0xFF08; // ( （
  final close = b == 0x29 || b == 0xFF09; // ) ）
  return open && close;
}

/// 剥掉背景人声行首尾片段的括号（就地修改），并丢弃因此变空的片段。
void trimBgParentheses(List<LyricFragment> frags) {
  if (frags.isEmpty) return;
  final first = frags.first;
  if (first.text.isNotEmpty) {
    frags[0] = _copyFragmentText(first, first.text.substring(1));
  }
  final lastIdx = frags.length - 1;
  final last = frags[lastIdx];
  if (last.text.isNotEmpty) {
    frags[lastIdx] = _copyFragmentText(
      last,
      last.text.substring(0, last.text.length - 1),
    );
  }
  frags.removeWhere((f) => f.text.isEmpty);
}

/// 补齐逐字片段的缺失时长：以「下一字起始（或行尾）」为当前字结束。
/// AMLL 逐字推进依赖每个 word 的 endTime；缺失时若整行等分会与源
/// 逐字时间轴错位，取最近邻更稳。
List<LyricFragment>? _fillFragmentDurations(
  List<LyricFragment>? frags,
  int lineStart,
  int lineEnd,
) {
  if (frags == null || frags.isEmpty) return frags;
  if (frags.every((f) => f.durationMs != null && f.durationMs! > 0)) {
    return frags;
  }
  final out = <LyricFragment>[];
  for (var j = 0; j < frags.length; j++) {
    final f = frags[j];
    var dur = f.durationMs;
    if (dur == null || dur <= 0) {
      final nextStart = j + 1 < frags.length
          ? frags[j + 1].startMs
          : (lineEnd - lineStart);
      dur = nextStart - f.startMs;
      if (dur <= 0) dur = 400;
    }
    out.add(
      LyricFragment(
        text: f.text,
        startMs: f.startMs,
        durationMs: dur,
        agentId: f.agentId,
        agentType: f.agentType,
        vocalSide: f.vocalSide,
      ),
    );
  }
  return out;
}

/// 独立说话人标记行（如 KRC / LRC 对唱间的 `牧言：` / `胖虎：`）→ 说话人名字。
///
/// 只认整行「短名字 + 末尾冒号」（不含句读 / 换行，名字最长 24 字符），
/// 避免把歌词正文里的冒号句误当说话人。对唱左右归属不靠名字猜，由
/// `lyric_roles.dart` 结合 TTML `ttm:agent` 行对齐结果判定。
String? speakerMarkerOfLine(String text) {
  final m = RegExp(r'^\s*([^:：\r\n，。！？、,.!?]{1,24}?)\s*[：:]\s*$')
      .firstMatch(text);
  if (m == null) return null;
  final name = m.group(1)!.trim();
  return name.isEmpty ? null : name;
}

/// 由播放位置（毫秒）取当前歌词组索引；无命中返回 -1。
int lyricIndexAt(List<LyricGroup> groups, int positionMs) {
  if (groups.isEmpty) return -1;
  var lo = 0;
  var hi = groups.length - 1;
  var ans = -1;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    if (groups[mid].original.timeMs <= positionMs) {
      ans = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  return ans;
}

/// 指针位置对应的非空歌词行文本；无命中 / 空行返回 null。
///
/// 进度条悬停提示（播放条 / 全屏播放器）共用。
String? lyricTextAt(List<LyricGroup> groups, int positionMs) {
  final i = lyricIndexAt(groups, positionMs);
  if (i < 0 || i >= groups.length) return null;
  final text = groups[i].original.text.trim();
  return text.isEmpty ? null : text;
}

/// 最近歌词行起始毫秒（拖动进度条松手吸附用）；无歌词返回 null。
double? nearestLyricMs(List<LyricGroup> groups, double ms) {
  if (groups.isEmpty) return null;
  var best = groups.first.original.timeMs.toDouble();
  var bestDist = (best - ms).abs();
  for (final g in groups) {
    final d = (g.original.timeMs - ms).abs();
    if (d < bestDist) {
      bestDist = d;
      best = g.original.timeMs.toDouble();
    }
  }
  return best;
}

/// 复制片段并替换文本（保留声部 / 逐字元数据）。
LyricFragment _copyFragmentText(LyricFragment f, String text) => LyricFragment(
  text: text,
  startMs: f.startMs,
  durationMs: f.durationMs,
  agentId: f.agentId,
  agentType: f.agentType,
  vocalSide: f.vocalSide,
);
