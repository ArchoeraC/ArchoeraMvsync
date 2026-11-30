// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../mcp_tools.dart';

List<McpTool> _downloadTools(McpActions api) => [
  // ── 下载 ─────────────────────────────────────────────────────
  McpTool(
    name: 'download_list',
    title: '下载任务列表',
    description: '返回当前下载任务及其状态、进度。',
    capability: McpCapability.download,
    readOnly: true,
    inputSchema: _schema({
      'limit': _intProp('返回条数', min: 1, max: 200, default_: 50),
    }),
    handle: (args) async => api.downloadList(
      _optInt(args, 'limit', min: 1, max: 200, fallback: 50),
    ),
  ),
  McpTool(
    name: 'download_add',
    title: '添加下载',
    description: '把曲目加入下载队列（用 ref / track / source+id 指定；quality 缺省用设置默认档）。',
    capability: McpCapability.download,
    inputSchema: _schema({
      ..._trackProperties(),
      'quality': _enumProp('音质档位', audioQualityLevels),
    }),
    handle: (args) => api.downloadAdd(args),
  ),
  McpTool(
    name: 'download_cancel',
    title: '取消下载',
    description: '取消指定下载任务。',
    capability: McpCapability.download,
    inputSchema: _schema(
      {'taskId': _stringProp('任务 id', minLength: 1)},
      required: ['taskId'],
    ),
    handle: (args) async => api.downloadCancel(_reqString(args, 'taskId')),
  ),
  McpTool(
    name: 'download_remove',
    title: '移除下载任务',
    description: '从下载列表移除任务记录（不删除已下载文件）。',
    capability: McpCapability.download,
    inputSchema: _schema(
      {'taskId': _stringProp('任务 id', minLength: 1)},
      required: ['taskId'],
    ),
    handle: (args) async => api.downloadRemove(_reqString(args, 'taskId')),
  ),
];
