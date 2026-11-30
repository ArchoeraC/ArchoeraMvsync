// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../mcp_tools.dart';

extension McpDownloadActions on McpActions {
  // ── 下载 ─────────────────────────────────────────────────────

  Map<String, Object?> downloadList(int limit) {
    final tasks = _ref.read(downloadControllerProvider).tasks;
    return {
      'total': tasks.length,
      'tasks': [
        for (final task in tasks.take(limit))
          {
            'taskId': task.taskId,
            'title': task.title,
            'artist': task.artist,
            'album': task.album,
            'source': task.source,
            'quality': task.quality,
            'status': task.status,
            'received': task.received,
            'total': task.total,
            'speed': task.speed,
            'progress': task.progress,
            'filePath': task.filePath,
            'actualQuality': task.actualQuality,
            'error': task.error,
          },
      ],
    };
  }

  /// 入队下载（元数据来自搜索结果 / 曲库 / 收藏列表；URL 解析在下载引擎内）。
  Future<Object?> downloadAdd(Map<String, dynamic> args) async {
    final track = resolveTrack(args);
    final quality = _optString(args, 'quality');
    final notifier = _ref.read(downloadControllerProvider.notifier);
    await notifier.ensureEngine();
    final taskId = notifier.enqueue(track, quality: quality);
    if (taskId == null) {
      throw const McpActionException('unavailable', '下载入队失败（引擎不可用）');
    }
    return {'ok': true, 'taskId': taskId};
  }

  Object? downloadCancel(String taskId) {
    _ref.read(downloadControllerProvider.notifier).cancel(taskId);
    return _ok();
  }

  Object? downloadRemove(String taskId) {
    _ref.read(downloadControllerProvider.notifier).removeTask(taskId);
    return _ok();
  }
}
