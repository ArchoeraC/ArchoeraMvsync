// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../search_service.dart';

/// 生命周期与诊断组：启停、索引删除、释放、健康快照刷新与测试接缝重置。
///
/// 需要 [cancel] / [ensureIndex] 等构建组入口，故在类上须排在 build 组之后。
mixin _SearchLifecycle on _SearchServiceCore, _SearchBuild {
  /// 刷新健康快照（诊断用）：在**后台 isolate**读 `era_search_health`，
  /// 绝不抛异常。
  ///
  /// - 未启用 / 模块未加载 / 构建门被占用：只返回现有缓存（可能为 null），
  ///   不抢占构建资源；
  /// - 读取失败：记录 warn 后返回旧缓存；成功则替换缓存。
  ///
  /// 生产常态是：索引打开时 [_checkDataPackLocked] 已填充快照，这里只用于
  /// 「设置页打开 / 重建完成」时按需补一次，避免 UI 线程做 IO。
  Future<Map<String, dynamic>?> refreshHealth() async {
    if (_disposed) return _healthSnapshot;

    // 测试接缝优先：用假载荷直接填充，不触碰原生库（与数据包校验同一 seam）。
    final override = debugDataPackHealthOverride;
    if (override != null) {
      try {
        _healthSnapshot = override();
      } catch (err) {
        Log.w('search', '健康快照接缝失败（保留旧值）: $err');
      }
      return _healthSnapshot;
    }

    if (!enabled || _gateBusy) return _healthSnapshot;
    final soPath = _soPath;
    if (soPath == null) return _healthSnapshot;
    try {
      final snapshot = await IndexerLibrary.healthInIsolate(
        soPath: soPath,
        indexPath: SearchService.defaultSearchDbPath(),
      );
      if (_disposed) return null;
      _healthSnapshot = snapshot;
      return snapshot;
    } catch (err) {
      Log.w('search', '健康快照刷新失败（保留旧值）: $err');
      return _healthSnapshot;
    }
  }

  /// 停止接管（总开关关闭时调用）：取消在途构建、关闭只读连接、置为未启用。
  ///
  /// **不删除** `search.db`（派生数据默认保留，避免每次开关都全量重建）；
  /// 需要释放空间走 [deleteIndex]。总开关关闭后 [search] 本就返回 null，
  /// 这里额外：
  /// - 经 [cancel] 请求取消在途 `era_index_run`（透传 `era_index_cancel`；无在途
  ///   构建时为 no-op）——**不绕过构建门**，只是取消信号，门内关键段仍串行；
  /// - 释放连接；进行中的构建会在其门内段结束时发现总开关已关（`!enabled`）
  ///   而**放弃重开**（不复活连接），状态回到 [LocalSearchStatus.disabled]。
  void deactivate() {
    if (_disposed) return;
    cancel();
    _closeIndexLocked();
    _healthSnapshot = null;
    _status = LocalSearchStatus.disabled;
  }

  /// 删除派生索引（`search.db` 及其 WAL 侧车）；总开关仍开启时下次搜索重建。
  ///
  /// 经构建门串行：**不与构建并发**（避免删除正在进行写入的 `search.db`）。
  Future<void> deleteIndex() async {
    await _serialize(() async {
      if (_disposed) return;
      _closeIndexLocked();
      _healthSnapshot = null;
      final path = SearchService.defaultSearchDbPath();
      // T3.13 起索引本体是 search.era/（CURRENT + 世代文件）；旧的 search.db
      // 及其 WAL 侧车只作残留清理，不能只删 search.db。
      final eraDir = Directory(
        '${File(path).parent.path}${Platform.pathSeparator}search.era',
      );
      try {
        if (eraDir.existsSync()) eraDir.deleteSync(recursive: true);
      } catch (_) {
        // 删除失败不阻断（下次构建覆盖 / 交由用户处理）
      }
      for (final suffix in const ['', '-wal', '-shm']) {
        try {
          final file = File('$path$suffix');
          if (file.existsSync()) file.deleteSync();
        } catch (_) {
          // 删除失败不阻断（下次构建覆盖 / 交由用户处理）
        }
      }
      _status = LocalSearchStatus.disabled;
    });
  }

  /// 关闭只读连接并释放回调。
  ///
  /// 设置关闭标志（后续入口拒绝开新连接）、请求取消在途 `era_index_run`；在途
  /// 关键段发现已关闭后**不再开新连接**。绝不抛异常。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    cancel();
    _closeIndexLocked();
    _healthSnapshot = null;
    if (!_progressDisposed) {
      _progressDisposed = true;
      progress.dispose();
    }
    _status = LocalSearchStatus.disabled;
  }

  /// 测试接缝：直接设置状态（仅单测使用；供 UI 断言错误文案）。
  @visibleForTesting
  void debugSetStatus(LocalSearchStatus status) => _status = status;

  /// 测试接缝：把单例恢复到初始可用状态（仅单测使用）。
  ///
  /// `dispose()` 不可逆；需要在其后继续用单例的测试在此重置。
  @visibleForTesting
  void debugReset() {
    _index?.close();
    _index = null;
    _lib = null;
    _soPath = null;
    _disposed = false;
    _progressDisposed = false;
    _gateTail = Future<void>.value();
    _gateOccupancy = 0;
    _status = LocalSearchStatus.disabled;
    lastResult = null;
    _buildFailure = null;
    _healthSnapshot = null;
    debugReindexOverride = null;
    debugBuildExecutor = null;
    debugCancelOverride = null;
    debugDataPackHealthOverride = null;
    SearchService.debugSearchDbPathOverride = null;
    SearchService.debugLibraryDbPathOverride = null;
    _startupWarmUpTriggered = false;
    progress = ValueNotifier<IndexerProgress?>(null);
  }
}
