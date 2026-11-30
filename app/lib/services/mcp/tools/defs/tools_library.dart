// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../mcp_tools.dart';

List<McpTool> _searchTools(McpActions api) => [
  // ── 在线搜索 ──────────────────────────────────────────────────
  McpTool(
    name: 'search_online',
    title: '在线搜索歌曲',
    description: '在指定音源搜索歌曲，返回带 ref 的曲目列表（可再用于 play_track/queue_add）。',
    capability: McpCapability.search,
    readOnly: true,
    openWorld: true,
    inputSchema: _schema(
      {
        'source': _enumProp('音源', const ['netease', 'kugou', 'qqmusic']),
        'query': _stringProp('搜索关键词', minLength: 1, maxLength: 200),
        'limit': _intProp('每页条数', min: 1, max: 50, default_: 20),
        'page': _intProp('页码（从 1 开始）', min: 1, max: 100, default_: 1),
      },
      required: ['source', 'query'],
    ),
    handle: (args) => api.searchOnline(
      source: _reqString(args, 'source'),
      query: _reqString(args, 'query'),
      limit: _optInt(args, 'limit', min: 1, max: 50, fallback: 20),
      page: _optInt(args, 'page', min: 1, max: 100, fallback: 1),
    ),
  ),
  McpTool(
    name: 'search_all',
    title: '跨音源搜索',
    description: '在全部已启用音源同时搜索并汇总结果。',
    capability: McpCapability.search,
    readOnly: true,
    openWorld: true,
    inputSchema: _schema(
      {
        'query': _stringProp('搜索关键词', minLength: 1, maxLength: 200),
        'limitPerSource': _intProp('每个音源条数', min: 1, max: 30, default_: 10),
      },
      required: ['query'],
    ),
    handle: (args) => api.searchAll(
      query: _reqString(args, 'query'),
      limitPerSource: _optInt(
        args,
        'limitPerSource',
        min: 1,
        max: 30,
        fallback: 10,
      ),
    ),
  ),
];

List<McpTool> _libraryTools(McpActions api) => [
  // ── 本地曲库 ──────────────────────────────────────────────────
  McpTool(
    name: 'library_search',
    title: '搜索本地曲库',
    description: '按标题/歌手/专辑搜索本地曲库（query 省略则按标题列出全部）。',
    capability: McpCapability.library,
    readOnly: true,
    inputSchema: _schema({
      'query': _stringProp('关键词', maxLength: 200),
      'limit': _intProp('返回条数', min: 1, max: 200, default_: 50),
      'offset': _intProp('偏移', min: 0, default_: 0),
    }),
    handle: (args) async => api.librarySearch(
      query: _optString(args, 'query'),
      limit: _optInt(args, 'limit', min: 1, max: 200, fallback: 50),
      offset: _optInt(args, 'offset', min: 0, fallback: 0),
    ),
  ),
  McpTool(
    name: 'library_random',
    title: '随机本地曲目',
    description: '从本地曲库随机抽取若干曲目。',
    capability: McpCapability.library,
    readOnly: true,
    inputSchema: _schema({
      'limit': _intProp('条数', min: 1, max: 100, default_: 20),
    }),
    handle: (args) async => api.libraryRandom(
      limit: _optInt(args, 'limit', min: 1, max: 100, fallback: 20),
    ),
  ),
  McpTool(
    name: 'library_stats',
    title: '本地曲库统计',
    description: '返回本地曲库曲目数、总大小与总时长。',
    capability: McpCapability.library,
    readOnly: true,
    inputSchema: _schema(const {}),
    handle: (args) async => api.libraryStats(),
  ),
];

List<McpTool> _collectionTools(McpActions api) => [
  // ── 收藏（红心） ─────────────────────────────────────────────
  McpTool(
    name: 'get_like_status',
    title: '查询收藏状态',
    description: '查询指定曲目是否已被收藏（红心）。',
    capability: McpCapability.collection,
    readOnly: true,
    inputSchema: _trackArgsSchema(),
    handle: (args) async => api.likeStatus(args),
  ),
  McpTool(
    name: 'like_track',
    title: '收藏曲目',
    description: '将指定曲目加入收藏（红心）。',
    capability: McpCapability.collection,
    inputSchema: _trackArgsSchema(),
    handle: (args) => api.setLiked(args, true),
  ),
  McpTool(
    name: 'unlike_track',
    title: '取消收藏曲目',
    description: '将指定曲目移出收藏（红心）。',
    capability: McpCapability.collection,
    inputSchema: _trackArgsSchema(),
    handle: (args) => api.setLiked(args, false),
  ),
  McpTool(
    name: 'list_liked',
    title: '收藏列表',
    description: '返回某音源「我喜欢的」列表（首次访问触发加载；未登录为空）。',
    capability: McpCapability.collection,
    readOnly: true,
    openWorld: true,
    inputSchema: _schema(
      {
        'source': _enumProp('音源', const ['netease', 'kugou', 'qqmusic']),
        'limit': _intProp('返回条数', min: 1, max: 500, default_: 100),
      },
      required: ['source'],
    ),
    handle: (args) => api.listLiked(
      source: _reqString(args, 'source'),
      limit: _optInt(args, 'limit', min: 1, max: 500, fallback: 100),
    ),
  ),
];
