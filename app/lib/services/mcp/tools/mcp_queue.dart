// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../mcp_tools.dart';

extension McpQueueActions on McpActions {
  // ── 队列 ──────────────────────────────────────────────────────
  Map<String, Object?> queueStatus() {
    final s = _state;
    return {
      'index': s.queueIndex,
      'repeatMode': s.repeatMode,
      'shuffle': s.shuffle,
      'tracks': [
        for (var i = 0; i < s.queue.length; i++)
          {
            ...trackToJson(s.queue[i]),
            'index': i,
            'isCurrent': i == s.queueIndex,
          },
      ],
    };
  }

  /// 解析「曲目引用」：支持完整 `track` 对象、`ref`（`source:id`），
  /// 或 `source` + `id`（本地曲库额外按 id 回退查询）。
  Track resolveTrack(Map<String, dynamic> args) {
    final rawTrack = args['track'];
    if (rawTrack is Map) {
      return Track.fromJson(Map<String, dynamic>.from(rawTrack));
    }
    final ref = _optString(args, 'ref');
    if (ref != null && ref.isNotEmpty) {
      final cached = _tracks.get(ref);
      if (cached != null) return cached;
    }
    var source = _optString(args, 'source');
    var id = _optString(args, 'id');
    // 未缓存时把 ref（`source:id`）拆分为 source + id（两侧均须非空）。
    if ((source == null || source.isEmpty || id == null || id.isEmpty) &&
        ref != null &&
        ref.isNotEmpty) {
      final sep = ref.indexOf(':');
      if (sep > 0 && sep < ref.length - 1) {
        source = ref.substring(0, sep);
        id = ref.substring(sep + 1);
      }
    }
    if (source != null && source.isNotEmpty && id != null && id.isNotEmpty) {
      final cached = _tracks.get('$source:$id');
      if (cached != null) return cached;
      if (source == 'local') {
        final row = _localRowById(id);
        if (row != null) return trackFromRow(row);
      }
      return Track(
        id: id,
        title: _optString(args, 'title') ?? id,
        source: source,
      );
    }
    throw const McpActionException(
      'invalid_argument',
      '缺少曲目引用：请提供 track、ref 或 source+id',
    );
  }

  List<Track> resolveTrackList(Object? raw) {
    if (raw is! List || raw.isEmpty) {
      throw const McpActionException('invalid_argument', 'tracks 必须是非空数组');
    }
    return [for (final item in raw) _resolveItem(item)];
  }

  Track _resolveItem(Object? item) {
    if (item is String) {
      final cached = _tracks.get(item);
      if (cached != null) return cached;
      throw McpActionException('not_found', '未知曲目引用: $item');
    }
    if (item is Map) return resolveTrack(Map<String, dynamic>.from(item));
    throw const McpActionException(
      'invalid_argument',
      'tracks 元素必须是 ref 字符串或曲目对象',
    );
  }

  Future<Object?> playTrack(Map<String, dynamic> args) async {
    final track = resolveTrack(args);
    await _player.playTrack(track);
    return {'ok': true, 'ref': McpTrackCache.refOf(track)};
  }

  Future<Object?> playTracks(List<Track> tracks, {int startIndex = 0}) async {
    await _player.playQueue(tracks, startIndex: startIndex);
    return {'ok': true, 'count': tracks.length, 'startIndex': startIndex};
  }

  Future<Object?> queueAdd(
    List<Track> tracks, {
    String position = 'next',
  }) async {
    for (final track in tracks) {
      if (position == 'end') {
        _player.appendToQueue(track);
      } else {
        _player.insertToQueue(track);
      }
    }
    return {'ok': true, 'count': tracks.length, 'position': position};
  }

  Future<Object?> queuePlayIndex(int index) async {
    final len = _state.queue.length;
    if (index < 0 || index >= len) {
      throw McpActionException('not_found', '队列索引越界: $index（共 $len 首）');
    }
    await _player.playAtIndex(index);
    return _ok();
  }

  Future<Object?> queueRemove(int index) async {
    final len = _state.queue.length;
    if (index < 0 || index >= len) {
      throw McpActionException('not_found', '队列索引越界: $index（共 $len 首）');
    }
    await _player.removeFromQueue(index);
    return _ok();
  }

  Object? queueMove(int from, int to) {
    final len = _state.queue.length;
    if (from < 0 || from >= len || to < 0 || to >= len) {
      throw McpActionException('not_found', '队列索引越界: $from→$to（共 $len 首）');
    }
    _player.moveInQueue(from, to);
    return _ok();
  }

  Future<Object?> queueClear() async {
    await _player.clearQueue();
    return _ok();
  }
}
