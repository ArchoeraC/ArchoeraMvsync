// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../mcp_tools.dart';

List<McpTool> _preferenceTools(McpActions api) => [
  // ── 偏好只读 ──────────────────────────────────────────────────
  McpTool(
    name: 'get_preferences',
    title: '读取应用偏好',
    description: '只读返回应用偏好（敏感键一律剔除）；可用 keys 限定返回的键。',
    capability: McpCapability.preferences,
    readOnly: true,
    inputSchema: _schema({
      'keys': _arrayProp('仅返回这些键', const {'type': 'string'}),
    }),
    handle: (args) async {
      final raw = args['keys'];
      final keys = raw is List
          ? raw.whereType<String>().toList(growable: false)
          : null;
      return api.preferences(keys: keys);
    },
  ),
];

List<McpTool> _appearanceTools(McpActions api) => [
  // ── 外观 ──────────────────────────────────────────────────────
  McpTool(
    name: 'set_theme_mode',
    title: '设置主题模式',
    description: '切换亮色 / 暗色 / 跟随系统。',
    capability: McpCapability.appearance,
    inputSchema: _schema(
      {
        'mode': _enumProp('主题模式', const ['light', 'dark', 'system']),
      },
      required: ['mode'],
    ),
    handle: (args) async => api.setThemeMode(_reqString(args, 'mode')),
  ),
];

List<McpTool> _historyTools(McpActions api) => [
  // ── 播放历史 ─────────────────────────────────────────────────
  McpTool(
    name: 'history_list',
    title: '播放历史',
    description: '按时间倒序返回播放历史（最近在前）。',
    capability: McpCapability.history,
    readOnly: true,
    inputSchema: _schema({
      'limit': _intProp('返回条数', min: 1, max: 500, default_: 50),
    }),
    handle: (args) async =>
        api.historyList(_optInt(args, 'limit', min: 1, max: 500, fallback: 50)),
  ),
  McpTool(
    name: 'history_clear',
    title: '清空播放历史',
    description: '清空全部播放历史（不可恢复）。',
    capability: McpCapability.history,
    inputSchema: _schema(const {}),
    handle: (args) async => api.historyClear(),
  ),
];
