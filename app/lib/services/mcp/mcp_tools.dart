// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// MCP 控制的动作层：把播放器 / 队列 / 搜索 / 曲库 / 偏好收敛为一组与传输
/// 无关的方法，并用 [buildMcpTools] 暴露统一的「工具目录」。
///
/// MCP 的 `tools/list` / `tools/call`、REST 的 `/api/tools/*`、WebSocket 的
/// JSON-RPC 请求都共用本目录：一处定义、三处可用，避免协议实现各自漂移。
library;

import 'dart:io' show Platform;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' show ThemeMode;

import '../../app/theme_provider.dart';
import '../../l10n/l10n.dart';
import '../../stores/app_prefs.dart';
import '../../stores/lyrics_provider.dart';
import '../../stores/providers.dart';
import '../../utils/app_version.dart';
import '../downloader/download_controller.dart';
import '../netease/track.dart';
import '../playback/playback_notifier.dart';
import '../playback/playback_state.dart';
import '../playback/sleep_timer.dart';
import '../scanner/local_track.dart';
import '../scanner/tracks_db.dart';
import '../source/source_platform.dart';
import 'mcp_models.dart';

part 'tools/mcp_playback.dart';
part 'tools/mcp_queue.dart';
part 'tools/mcp_library.dart';
part 'tools/mcp_download.dart';
part 'tools/mcp_prefs.dart';
part 'tools/mcp_tool_defs.dart';
part 'tools/defs/args.dart';
part 'tools/defs/tools_playback.dart';
part 'tools/defs/tools_queue.dart';
part 'tools/defs/tools_library.dart';
part 'tools/defs/tools_download.dart';
part 'tools/defs/tools_system.dart';

/// 一个可被 MCP 调用的工具（MCP tool / REST 动作 / WS 方法）。
class McpTool {
  const McpTool({
    required this.name,
    required this.title,
    required this.description,
    required this.capability,
    required this.inputSchema,
    required this.handle,
    this.readOnly = false,
    this.idempotent = true,
    this.openWorld = false,
  });

  /// 稳定方法名（`snake_case`，同时作为 MCP 工具名与 WS 方法名）。
  final String name;

  /// 人类可读标题（MCP `title`）。
  final String title;

  final String description;

  /// 所属能力组（决定是否暴露）。
  final McpCapability capability;

  /// JSON Schema（`type: object`）。
  final Map<String, Object?> inputSchema;

  /// 调用实现；返回 JSON 可序列化结果。
  final Future<Object?> Function(Map<String, dynamic> args) handle;

  final bool readOnly;
  final bool idempotent;

  /// 是否访问外部世界（在线搜索为 true）。
  final bool openWorld;

  /// MCP 工具注解（标准 `ToolAnnotations`）。
  Map<String, Object?> get annotations => {
    'title': title,
    'readOnlyHint': readOnly,
    'destructiveHint': false,
    'idempotentHint': idempotent,
    'openWorldHint': openWorld,
  };
}

/// 动作层：持有一个 Riverpod [Ref]（应用根作用域），并复用有界曲目缓存。
class McpActions {
  McpActions(this._ref, this._tracks);

  final Ref _ref;
  final McpTrackCache _tracks;

  PlaybackState get _state => _ref.read(playbackProvider);
  PlaybackNotifier get _player => _ref.read(playbackProvider.notifier);
  AppPrefs get _prefs => _ref.read(appPrefsProvider);

  Map<String, Object?> _ok() => const {'ok': true};

  // ── 只读 ──────────────────────────────────────────────────────

  Map<String, Object?> status() => playbackStateToJson(_state);

  Map<String, Object?> nowPlaying() {
    final s = _state;
    return {
      'playing': s.playing,
      'buffering': s.buffering,
      'positionMs': s.position.inMilliseconds,
      'durationMs': s.duration.inMilliseconds,
      'track': s.track == null ? null : trackToJson(s.track!),
      'title': s.title,
      'subtitle': s.subtitle,
    };
  }
}
