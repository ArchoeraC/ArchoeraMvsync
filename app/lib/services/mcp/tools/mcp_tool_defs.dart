// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../mcp_tools.dart';

/// 构建完整工具目录（顺序即 MCP `tools/list` 顺序）。
List<McpTool> buildMcpTools(McpActions api) => [
  ..._readOnlyTools(api),
  ..._playbackControlTools(api),
  ..._queueTools(api),
  ..._searchTools(api),
  ..._libraryTools(api),
  ..._preferenceTools(api),
  ..._sleepTimerTools(api),
  ..._appearanceTools(api),
  ..._collectionTools(api),
  ..._lyricsTools(api),
  ..._downloadTools(api),
  ..._historyTools(api),
];
