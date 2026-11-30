// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../mcp_tools.dart';

List<McpTool> _queueTools(McpActions api) => [
  // ── 队列 ──────────────────────────────────────────────────────
  McpTool(
    name: 'play_track',
    title: '播放指定曲目',
    description: '播放指定曲目（优先用搜索结果返回的 ref；也可传完整 track 对象或 source+id）。',
    capability: McpCapability.playback,
    idempotent: false,
    inputSchema: _schema({
      'ref': _stringProp('曲目引用（source:id）'),
      'track': {'type': 'object', 'description': '完整曲目对象（Track.toJson 形状）'},
      'source': _stringProp('音源（与 id 搭配）'),
      'id': _stringProp('曲目 id（与 source 搭配）'),
      'title': _stringProp('标题（无缓存时的最小曲目）'),
    }),
    handle: (args) => api.playTrack(args),
  ),
  McpTool(
    name: 'play_tracks',
    title: '播放曲目列表',
    description: '用给定曲目列表替换播放队列并开始播放。',
    capability: McpCapability.playback,
    idempotent: false,
    inputSchema: _schema(
      {
        'tracks': _arrayProp('曲目引用数组（ref 字符串或曲目对象）', const {}),
        'startIndex': _intProp('起始索引', min: 0, default_: 0),
      },
      required: ['tracks'],
    ),
    handle: (args) async => api.playTracks(
      api.resolveTrackList(args['tracks']),
      startIndex: _optInt(args, 'startIndex', min: 0, fallback: 0),
    ),
  ),
  McpTool(
    name: 'queue_add',
    title: '添加到队列',
    description: '把曲目加入播放队列；position 为 next（当前曲之后，默认）或 end（队尾）。',
    capability: McpCapability.queue,
    inputSchema: _schema(
      {
        'tracks': _arrayProp('曲目引用数组（ref 字符串或曲目对象）', const {}),
        'position': _enumProp('插入位置', const ['next', 'end']),
      },
      required: ['tracks'],
    ),
    handle: (args) async => api.queueAdd(
      api.resolveTrackList(args['tracks']),
      position: _optString(args, 'position') ?? 'next',
    ),
  ),
  McpTool(
    name: 'queue_play_index',
    title: '播放队列指定项',
    description: '播放当前队列中指定索引的曲目。',
    capability: McpCapability.queue,
    idempotent: false,
    inputSchema: _schema(
      {'index': _intProp('队列索引', min: 0)},
      required: ['index'],
    ),
    handle: (args) => api.queuePlayIndex(_optInt(args, 'index', min: 0)),
  ),
  McpTool(
    name: 'queue_remove',
    title: '移除队列项',
    description: '从播放队列移除指定索引的曲目。',
    capability: McpCapability.queue,
    inputSchema: _schema(
      {'index': _intProp('队列索引', min: 0)},
      required: ['index'],
    ),
    handle: (args) => api.queueRemove(_optInt(args, 'index', min: 0)),
  ),
  McpTool(
    name: 'queue_move',
    title: '调整队列顺序',
    description: '把队列中的曲目从 from 移动到 to。',
    capability: McpCapability.queue,
    inputSchema: _schema(
      {'from': _intProp('源索引', min: 0), 'to': _intProp('目标索引', min: 0)},
      required: ['from', 'to'],
    ),
    handle: (args) async => api.queueMove(
      _optInt(args, 'from', min: 0),
      _optInt(args, 'to', min: 0),
    ),
  ),
  McpTool(
    name: 'queue_clear',
    title: '清空队列',
    description: '清空播放队列并停止播放。',
    capability: McpCapability.queue,
    inputSchema: _schema(const {}),
    handle: (args) => api.queueClear(),
  ),
];
