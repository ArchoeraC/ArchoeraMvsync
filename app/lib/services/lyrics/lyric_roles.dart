// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 对唱声部归属：把平台歌词里的独立 `说话人：` 标记行，与 TTML
/// `ttm:agent` 的逐行声部数据对齐，用真实声部判定左右，而非按名字猜。
///
/// 背景：KRC / QRC / YRC / LRC 等平台歌词只用独立 `牧言：` / `Jcool：` /
/// `欧阳：` 行切换演唱者，并不携带「谁和谁同一声部」的元数据；同名源之间
/// 标记也完全一致，按首个名字当主唱、其余都当对唱会在多人合唱曲（如
/// `Jcool / Vai / 欧阳 / 留 / Garyu`）把同组男声全部推到右侧。AMLL DB
/// TTML 的 `ttm:agent` 才是逐行声部的权威数据，因此引擎在发现说话人标记
/// 时去取 TTML 声部，按行文本 + 时间把每个说话人标签映射到真实声部轨道
/// （左 / 右 / 居中）并保留对应 `agentId` / `agentType`，再回填平台歌词
/// （保留平台翻译 / 音译 / 逐字标签）。
///
/// 无 TTML 时：仅当全曲恰好两种说话人时保留「先出现者左、另一人右」的
/// 二元兜底；3 人及以上不做名字推断（否则必然误分），只隐藏标记行。
library;

import 'lyric_line.dart';

/// 平台歌词是否包含可用的独立说话人标记行（≥2 个标记行且 ≥2 个不同名字）。
bool hasSpeakerMarkers(List<LyricGroup> groups) =>
    _detectSpeakerMarkers(groups) != null;

/// 把 TTML 声部（[roleLines] 的逐行 agent / `vocalSide`）对齐到平台歌词
/// [lyrics]：
/// - 识别并移除独立说话人标记行；
/// - 逐行按归一化文本 + 时间匹配 TTML 行，统计每个说话人落在左 / 右 / 居中
///   声部的票数，多数票即为该说话人的轨道；
/// - 无有效 TTML 票时仅两种说话人走二元兜底（先出现左、另一人右），
///   3 人及以上全部保持默认（不启用分栏、不按名字猜）。
///
/// [roleLines] 可以是 `parseTtmlLyrics` / `parseTtmlDocument` 的结果（用到
/// 文本、时间、agent、`agentType` 与 `vocalSide`）；为空表示无 TTML 可用。
List<LyricGroup> applyDuetRoles(
  List<LyricGroup> lyrics,
  List<LyricGroup> roleLines,
) {
  final markers = _detectSpeakerMarkers(lyrics);
  if (markers == null) return lyrics;

  final roles = <_RoleLine>[];
  for (final g in roleLines) {
    if (g.isBG) continue;
    final norm = _normalizeRoleText(g.original.text);
    if (norm.isEmpty) continue;
    final side =
        g.vocalSide ?? (g.isDuet ? LyricVocalSide.right : LyricVocalSide.left);
    roles.add(_RoleLine(norm, g.original.timeMs, side, g.agentId, g.agentType));
  }

  const sideOrder = [
    LyricVocalSide.left,
    LyricVocalSide.right,
    LyricVocalSide.center,
  ];
  final sideVotes = <String, Map<LyricVocalSide, int>>{};
  final agentVotes = <String, Map<String, int>>{};
  final agentTypes = <String, Map<LyricAgentType, int>>{};
  final matched = List<_RoleLine?>.filled(lyrics.length, null);
  if (roles.isNotEmpty) {
    for (var i = 0; i < lyrics.length; i++) {
      final speaker = markers.speakerOf[i];
      if (speaker == null) continue;
      final role = _matchRole(lyrics[i], roles);
      if (role == null) continue;
      matched[i] = role;
      final sv = sideVotes.putIfAbsent(speaker, () => {});
      sv[role.side] = (sv[role.side] ?? 0) + 1;
      if (role.agentId != null && role.agentId!.isNotEmpty) {
        final av = agentVotes.putIfAbsent(speaker, () => {});
        av[role.agentId!] = (av[role.agentId!] ?? 0) + 1;
      }
      if (role.agentType != null) {
        final tv = agentTypes.putIfAbsent(speaker, () => {});
        tv[role.agentType!] = (tv[role.agentType!] ?? 0) + 1;
      }
    }
  }

  final sides = <String, LyricVocalSide>{};
  final speakerAgent = <String, String>{};
  final speakerAgentType = <String, LyricAgentType>{};
  for (final e in sideVotes.entries) {
    final votes = e.value;
    if (votes.isEmpty) continue;
    LyricVocalSide? bestSide;
    var bestCount = -1;
    for (final side in sideOrder) {
      final count = votes[side] ?? 0;
      if (count > bestCount) {
        bestCount = count;
        bestSide = side;
      }
    }
    if (bestSide != null && bestCount > 0) sides[e.key] = bestSide;
  }
  for (final e in agentVotes.entries) {
    final top = _topKey(e.value);
    if (top != null) speakerAgent[e.key] = top;
  }
  for (final e in agentTypes.entries) {
    final top = _topKey(e.value);
    if (top != null) speakerAgentType[e.key] = top;
  }
  // 无 TTML 有效票：只有恰好两名说话人时二元归属无歧义（先出现者左）。
  if (sides.isEmpty && markers.orderedSpeakers.length == 2) {
    sides[markers.orderedSpeakers[0]] = LyricVocalSide.left;
    sides[markers.orderedSpeakers[1]] = LyricVocalSide.right;
  }

  final out = <LyricGroup>[];
  for (var i = 0; i < lyrics.length; i++) {
    if (markers.markerIndices.contains(i)) continue;
    final speaker = markers.speakerOf[i];
    final g = lyrics[i];
    final role = matched[i];
    final side = speaker != null ? (sides[speaker] ?? role?.side) : g.vocalSide;
    final agentId = speaker != null
        ? (role?.agentId ?? speakerAgent[speaker] ?? g.agentId)
        : g.agentId;
    final agentType = speaker != null
        ? (role?.agentType ?? speakerAgentType[speaker] ?? g.agentType)
        : g.agentType;
    if (g.vocalSide == side &&
        g.agentId == agentId &&
        g.agentType == agentType) {
      out.add(g);
    } else {
      out.add(
        LyricGroup(
          original: g.original,
          translation: g.translation,
          translationFragments: g.translationFragments,
          romaji: g.romaji,
          romajiFragments: g.romajiFragments,
          fragments: g.fragments,
          endMs: g.endMs,
          isBG: g.isBG,
          agentId: agentId,
          agentType: agentType,
          vocalSide: side,
        ),
      );
    }
  }
  return out;
}

T? _topKey<T>(Map<T, int> counts) {
  T? best;
  var bestCount = 0;
  for (final e in counts.entries) {
    if (e.value > bestCount) {
      best = e.key;
      bestCount = e.value;
    }
  }
  return best;
}

class _RoleLine {
  const _RoleLine(
    this.norm,
    this.timeMs,
    this.side,
    this.agentId,
    this.agentType,
  );
  final String norm;
  final int timeMs;
  final LyricVocalSide side;
  final String? agentId;
  final LyricAgentType? agentType;
}

class _SpeakerMarkers {
  const _SpeakerMarkers(
    this.markerIndices,
    this.speakerOf,
    this.orderedSpeakers,
  );
  final Set<int> markerIndices;
  final Map<int, String> speakerOf;
  final List<String> orderedSpeakers;
}

_SpeakerMarkers? _detectSpeakerMarkers(List<LyricGroup> lyrics) {
  final labels = <(int, String)>[];
  final orderedSpeakers = <String>[];
  final seen = <String>{};
  for (var i = 0; i < lyrics.length; i++) {
    final g = lyrics[i];
    if (g.isBG) continue;
    final name = speakerMarkerOfLine(g.original.text);
    if (name == null) continue;
    labels.add((i, name));
    if (seen.add(name)) orderedSpeakers.add(name);
  }
  if (labels.length < 2 || orderedSpeakers.length < 2) return null;

  final markerIndices = {for (final e in labels) e.$1};
  final markerSpeaker = {for (final e in labels) e.$1: e.$2};
  final speakerOf = <int, String>{};
  String? current;
  for (var i = 0; i < lyrics.length; i++) {
    final marker = markerSpeaker[i];
    if (marker != null) {
      current = marker;
      continue;
    }
    if (current != null) speakerOf[i] = current;
  }
  return _SpeakerMarkers(markerIndices, speakerOf, orderedSpeakers);
}

_RoleLine? _matchRole(LyricGroup g, List<_RoleLine> roles) {
  final norm = _normalizeRoleText(g.original.text);
  if (norm.isEmpty) return null;
  final t = g.original.timeMs;
  _RoleLine? exact;
  var exactDt = 1 << 30;
  _RoleLine? contains;
  var containsDt = 1 << 30;
  for (final r in roles) {
    final dt = (r.timeMs - t).abs();
    if (dt > 6000) continue;
    if (r.norm == norm) {
      if (dt < exactDt) {
        exact = r;
        exactDt = dt;
      }
    } else if (norm.length >= 2 &&
        r.norm.length >= 2 &&
        (r.norm.contains(norm) || norm.contains(r.norm))) {
      if (dt < containsDt) {
        contains = r;
        containsDt = dt;
      }
    }
  }
  return exact ?? contains;
}

/// 对唱对齐用的文本归一化：去掉空白、标点与符号，拉丁转小写，
/// 消除来源间空格 / 全半角标点 / 大小写差异。
String _normalizeRoleText(String raw) {
  final sb = StringBuffer();
  for (final r in raw.runes) {
    if (_isRoleIgnorable(r)) continue;
    if (r >= 0x41 && r <= 0x5A) {
      sb.writeCharCode(r + 0x20);
    } else {
      sb.writeCharCode(r);
    }
  }
  return sb.toString();
}

bool _isRoleIgnorable(int r) {
  if (r <= 0x20) return true;
  if (r == 0xA0 || r == 0x3000) return true;
  if (r >= 0x21 && r <= 0x2F) return true;
  if (r >= 0x3A && r <= 0x40) return true;
  if (r >= 0x5B && r <= 0x60) return true;
  if (r >= 0x7B && r <= 0x7E) return true;
  if (r >= 0x2000 && r <= 0x206F) return true;
  if (r >= 0x3000 && r <= 0x303F) return true;
  if (r >= 0xFF00 && r <= 0xFF0F) return true;
  if (r >= 0xFF1A && r <= 0xFF20) return true;
  if (r >= 0xFF3B && r <= 0xFF40) return true;
  if (r >= 0xFF5B && r <= 0xFF65) return true;
  return false;
}
