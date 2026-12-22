// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 歌词数据模型 + LRC 解析（§10.2 歌词流水线第一步）。
///
/// 数据源：apis 包 lyric 层（纯 Dart 直连，nmGetLyricByQuery 等）取回的原生歌词文本，
/// 本模块解析为时间轴有序行；KRC 解密与解码在 apis 包内完成（kgDecodeKrc），
/// QRC 解密在 apis 包内完成（qmDecryptQrc），其**逐字正文**（含 XML 外壳）
/// 由本模块 [convertQrcToYrc] 归一化（Flutter 零依赖实现）。
library;

import 'lyric_script.dart';

part 'lyric_line/lyric_models.dart';
part 'lyric_line/lyric_utils.dart';
part 'lyric_line/lyric_lrc.dart';
part 'lyric_line/lyric_qrc.dart';
part 'lyric_line/lyric_yrc_eslrc.dart';

/// 解析翻译 / 音译（罗马音）行。
///
/// 子行通常已是标准 LRC，但 QM 的罗马音同样以 QRC XML 返回（`romajiFormat`
/// 标为 qrc）；先按 QRC 归一化再走 [parseLrc]，并剥掉可能残留的字级标签
/// （`<start,dur>`），保证译文/罗马音行是纯文本。
List<LyricLine> _parseSubLines(String text, String? format) {
  if (text.trim().isEmpty) return const [];
  var t = text;
  if (_isQrcContent(t, format ?? '')) {
    final converted = convertQrcToYrc(t);
    if (converted.trim().isNotEmpty) t = converted;
  }
  final out = parseLrc(t, keepEmpty: true);
  if (!t.contains('<')) return out;
  return [
    for (final l in out)
      LyricLine(
        timeMs: l.timeMs,
        text: l.text.replaceAll(RegExp(r'<[^>]*>'), '').trim(),
      ),
  ];
}

/// 解析主歌词（LRC / YRC / KRC / QRC / ESLRC / 增强 LRC）
/// + 可选翻译 → 时间轴有序、逐行对齐的歌词组。
///
/// - 行级时间戳格式同 [parseLrc]；多时间戳 = 重复行；
/// - QRC 先经 [convertQrcToYrc] 归一化（兼容历史缓存里的未解包 XML）；
/// - YRC/KRC 的 `<偏移,时长>字`、ESLRC 的 `<mm:ss>字`、增强 LRC 的行内
///   `[mm:ss]字` 都解析为 [LyricFragment]（行内相对偏移）；
/// - 行内尾随和声「主歌词（和声）」拆为紧随的背景行（对齐 AMLL）；
/// - 翻译 / 音译（罗马音）按各自 [translationFormat] / [romajiFormat]
///   解析（QM 罗马音为 QRC），再按「时间最近」归属到主行（容差 4s）。
List<LyricGroup> parseLyricGroups({
  required String content,
  required String format,
  String? translation,
  String? translationFormat,
  String? romaji,
  String? romajiFormat,
}) {
  // QRC 归一化：format 标记为 qrc，或内容带 XML 外壳（旧缓存未解包）。
  // 归一化无产出时保留原文，避免把「误标 qrc 的普通歌词」整首吞掉。
  var main = content;
  if (_isQrcContent(content, format)) {
    final converted = convertQrcToYrc(content);
    if (converted.trim().isNotEmpty) main = converted;
  }

  final rows = <_LyricRow>[];
  for (final raw in main.split('\n')) {
    rows.addAll(_parseRawLine(raw));
  }
  // 稳定排序：时间相同保持文档顺序（主行在前、背景子行紧随其后）。
  final order = List.generate(rows.length, (i) => i)
    ..sort((a, b) {
      final c = rows[a].timeMs.compareTo(rows[b].timeMs);
      return c != 0 ? c : a.compareTo(b);
    });
  final sorted = [for (final i in order) rows[i]];

  // 翻译对齐：每个主行挂「时间最近」的翻译行（容差内）
  // 翻译保留空正文行（keepEmpty）：KRC 译文首行常为空串占位，若丢弃
  // 会让翻译时间轴错位——0ms 主行会错误挂上后续真实翻译（如《登神》
  // 首行"NewJeans - 登神 (GODS)"错挂 1263ms 的"长阶"）。
  final transLines = _parseSubLines(translation ?? '', translationFormat);
  final transTimes = [for (final t in transLines) t.timeMs];
  final romaLines = _parseSubLines(romaji ?? '', romajiFormat);
  final romaTimes = [for (final t in romaLines) t.timeMs];

  /// 取与 [timeMs] 最近的行文本（容差 4s；空文本视为无内容）。
  String? nearestAt(List<LyricLine> lines, List<int> times, int timeMs) {
    if (times.isEmpty) return null;
    var lo = 0, hi = times.length - 1;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (times[mid] < timeMs) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    var best = lo;
    final dCur = (timeMs - times[lo]).abs();
    if (lo > 0 && (timeMs - times[lo - 1]).abs() < dCur) best = lo - 1;
    if ((timeMs - times[best]).abs() > 4000) return null;
    // 空文本视为无内容（空串渲染会占行高）
    final t = lines[best].text;
    return t.isEmpty ? null : t;
  }

  String? transAt(int timeMs) => nearestAt(transLines, transTimes, timeMs);
  String? romaAt(int timeMs) => nearestAt(romaLines, romaTimes, timeMs);

  // 交错译文合并 / 分层：本地下载与流媒体常见「主行 + 同时间戳译文」的
  // 交错结构（`[mm:ss.xx]原文` 后紧跟 `[mm:ss.xx]译文`），部分来源把译文排
  // 在原文前面，也有来源在 content 里又重复一份 translation 字段。归属按文字
  // 脚本判定（见 lyric_script.dart）：含假名 / 谚文的行优先当原文，纯汉字行在
  // 存在假名 / 谚文对照时当译文；中文歌 + 英文译文仍按位置保留中文原文。
  // 背景人声行（含尾随和声子行）不参与归位。
  final transExact = <int, String>{};
  for (final t in transLines) {
    final text = t.text.trim();
    if (text.isEmpty) continue;
    transExact.putIfAbsent(t.timeMs, () => text);
  }

  final groups = <LyricGroup>[];
  final hints = <int?>[];

  void addGroup(LyricGroup group, int? hint) {
    groups.add(group);
    hints.add(hint);
  }

  void flushMains(List<_LyricRow> rows, int timeMs) {
    if (rows.isEmpty) return;
    // 正文里与单独给出的译文重复的行先从主行候选里剔除（流媒体服务器常见：
    // lrc 已交错译文，同时又单独返回 translation）。
    var kept = rows;
    final exact = transExact[timeMs];
    if (rows.length > 1 && exact != null) {
      final key = normalizeLyricText(exact);
      final filtered = [
        for (final r in rows)
          if (normalizeLyricText(r.text) != key) r,
      ];
      if (filtered.isNotEmpty) kept = filtered;
    }
    final resolved = classifySameTimeLyricLines(
      [for (final r in kept) r.text],
      providedTranslation: transAt(timeMs),
      providedRomaji: romaAt(timeMs),
    );
    final main = kept[resolved.originalIndex];
    addGroup(
      LyricGroup(
        original: LyricLine(timeMs: main.timeMs, text: main.text),
        translation: resolved.translation,
        romaji: resolved.romaji,
        fragments: main.fragments,
        isBG: false,
      ),
      main.endHint,
    );
    // 同一时刻的多句日 / 韩文原文（对唱等）按独立主行输出。
    for (final index in resolved.separateIndices) {
      final row = kept[index];
      addGroup(
        LyricGroup(
          original: LyricLine(timeMs: row.timeMs, text: row.text),
          fragments: row.fragments,
        ),
        row.endHint,
      );
    }
  }

  var rowIndex = 0;
  while (rowIndex < sorted.length) {
    final timeMs = sorted[rowIndex].timeMs;
    var next = rowIndex;
    while (next < sorted.length && sorted[next].timeMs == timeMs) {
      next++;
    }
    final mains = <_LyricRow>[];
    final backgrounds = <_LyricRow>[];
    for (var i = rowIndex; i < next; i++) {
      final row = sorted[i];
      (row.isBg ? backgrounds : mains).add(row);
    }
    // 同一时间戳的所有正文行先归位（原文 / 译文 / 音译），背景人声行随后
    // 单独输出——行内尾随和声拆分出的背景行会插在原文与交错译文之间，
    // 不能让它们打断归位。
    flushMains(mains, timeMs);
    for (final bg in backgrounds) {
      addGroup(
        LyricGroup(
          original: LyricLine(timeMs: bg.timeMs, text: bg.text),
          fragments: bg.fragments,
          isBG: true,
        ),
        bg.endHint,
      );
    }
    rowIndex = next;
  }

  // 行结束时间后置计算：下一行起始即本行结束（末行给默认 4s 兜底）。
  // 显式行尾（ESLRC 末尾空标签）优先；主行后紧跟的**同时间**背景子行不占用
  // 「下一行」边界（它挂在主行上，不改变主行的高亮窗口）；异时间的背景行
  // （如独立和声段）照常作边界。
  final n = groups.length;
  final ends = List<int>.filled(n, 0);
  for (var i = 0; i < n; i++) {
    // 同时间的背景子行跟随主行窗口（含主行的显式行尾）。
    if (groups[i].isBG &&
        hints[i] == null &&
        i > 0 &&
        !groups[i - 1].isBG &&
        groups[i - 1].original.timeMs == groups[i].original.timeMs) {
      ends[i] = ends[i - 1];
      continue;
    }
    if (hints[i] != null) {
      ends[i] = hints[i]!;
      continue;
    }
    var j = i + 1;
    if (!groups[i].isBG) {
      while (j < n &&
          groups[j].isBG &&
          groups[j].original.timeMs == groups[i].original.timeMs) {
        j++;
      }
    }
    ends[i] = j < n
        ? groups[j].original.timeMs
        : groups[i].original.timeMs + 4000;
  }
  // 同步把缺失的逐字时长按「下一字/行尾」补齐（对齐 AMLL 字级推进）。
  return List.generate(n, (i) {
    final g = groups[i];
    final end = ends[i];
    return LyricGroup(
      original: g.original,
      translation: g.translation,
      romaji: g.romaji,
      fragments: _fillFragmentDurations(g.fragments, g.original.timeMs, end),
      endMs: end,
      isBG: g.isBG,
      agentId: g.agentId,
      agentType: g.agentType,
      vocalSide: g.vocalSide,
    );
  });
}
