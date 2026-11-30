// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../search_service.dart';

/// 索引构建组：构建门内的「构建 + 开库」关键段与公开触发入口。
///
/// 本组的方法都只依赖 [_SearchServiceCore] 的字段 / 门原语，故不依赖其它组。
mixin _SearchBuild on _SearchServiceCore {
  /// 确保索引就绪（必要时构建）；不可用返回 null。绝不抛异常。
  ///
  /// 需要构建 / 重开时经构建门串行；门内**再次**检查是否已就绪（可能被前一个
  /// 关键段建好），避免重复构建。
  Future<SearchIndex?> ensureIndex() async {
    if (_disposed) return null;
    if (!enabled) {
      _status = LocalSearchStatus.disabled;
      return null;
    }
    final current = _index;
    if (current != null && current.available) return current;
    return _serialize(() async {
      if (_disposed) return null;
      if (!enabled) {
        _status = LocalSearchStatus.disabled;
        return null;
      }
      // 门内复查：前一个关键段可能已建好索引，直接复用（不重复构建）。
      final existing = _index;
      if (existing != null && existing.available) return existing;
      return _buildAndOpenLocked(
        full: _needsFullBuild(),
        failMessage: '索引构建失败',
      );
    });
  }

  /// 强制全量重建索引（设置页「重建索引」）。经构建门串行；失败降级 error。
  Future<void> rebuild() async {
    if (_disposed || !enabled) return;
    await _serialize(() async {
      if (_disposed || !enabled) return;
      await _buildAndOpenLocked(full: true, failMessage: '索引重建失败');
    });
  }

  /// 增量重建索引（`.lrc` 子开关切换后调用）：只处理脏文档，完成后重开只读连接。
  ///
  /// `full:false` 交给 indexer 侧按 `(mtime, size)` 脏集增量——内嵌歌词变更、
  /// `.lrc` 开启 / 关闭（含清理）都能被识别，只重算受影响的曲目，
  /// **无需**用户手动「重建索引」（P3b-1 遗留风险，P4 修复）。
  ///
  /// 与 [rebuild] 一样经构建门串行、**失败降级**：任何失败置为 error 态并返回，
  /// 绝不抛到 UI；`search.db` 缺失 / schema 不符时回退全量，保证可用。
  Future<void> reindex() async {
    if (_disposed) return;
    final override = debugReindexOverride;
    if (override != null) return override();
    if (!enabled) return;
    await _serialize(() async {
      if (_disposed || !enabled) return;
      await _buildAndOpenLocked(
        full: _needsFullBuild(),
        failMessage: '索引增量更新失败',
      );
    });
  }

  /// 请求取消进行中的构建（透传 `era_index_cancel`）。
  bool cancel() {
    final override = debugCancelOverride;
    if (override != null) return override();
    try {
      return _lib?.cancel() ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 应用启动时的**后台预构建**（总开关开启才触发；幂等；失败静默）。
  ///
  /// 由启动引导（`app/bootstrap.dart` 的 [AuthBootstrap]）在偏好就绪后调用：
  /// - 总开关关闭 / 快照缺失：**不触碰**模块 / `search.db`（零成本，直接返回）；
  /// - 首次调用且总开关开启：后台跑 [ensureIndex]（不阻塞首帧）；后续调用因
  ///   [_startupWarmUpTriggered] 短路，且 [ensureIndex] 本身门内复查复用已有
  ///   构建，不会重复构建；
  /// - 任何失败（模块缺失 / 构建失败）由 [ensureIndex] 内部降级，这里再兜底
  ///   `catch`，**绝不抛到启动路径**（索引是派生数据，可随时重建）。
  Future<void> warmUpOnStartup() async {
    if (_startupWarmUpTriggered) return;
    if (!enabled) return; // 关闭态零成本：不加载模块 / 不建库 / 不查询。
    _startupWarmUpTriggered = true;
    try {
      await ensureIndex();
    } catch (err) {
      Log.w('search', '启动预构建索引失败（静默降级）: $err');
    }
  }

  // ---------------------------------------------------------------- 内部

  /// EraStore 缺失 / 未就绪 → 需要全量构建。
  bool _needsFullBuild() =>
      !SearchIndex.isAvailable(SearchService.defaultSearchDbPath());

  /// 构建 + 开库关键段（**必须**在构建门内调用；自身不取门）。
  ///
  /// 步骤：先确认索引器可用（模块缺失早退）→ 关闭旧连接（构建期间 [search]
  /// 回退 LIKE，不读陈旧数据）→ 跑构建 → 成功后开**唯一**新连接。
  /// 全程 `_disposed` / `enabled` 复查，关闭或总开关断开时不复活连接。
  Future<SearchIndex?> _buildAndOpenLocked({
    required bool full,
    required String failMessage,
  }) async {
    if (_disposed || !enabled) return null;
    final executor = debugBuildExecutor;
    if (executor == null) {
      final lib = _ensureLib();
      if (lib == null) {
        _status = LocalSearchStatus.error('未找到索引器模块');
        return null;
      }
    }
    // 替换前先关旧连接，保证任一时刻至多一个有效 `_index`。
    _closeIndexLocked();
    _status = LocalSearchStatus.building;

    if (executor != null) {
      try {
        final index = await executor(full: full);
        if (_disposed || !enabled) {
          index?.close();
          _status = LocalSearchStatus.disabled;
          return null;
        }
        _index = index;
        _status = index != null
            ? LocalSearchStatus.ready
            : LocalSearchStatus.error(failMessage);
        return index;
      } catch (err) {
        if (!_disposed) _status = LocalSearchStatus.error('$err');
        return null;
      }
    }

    final built = await _runBuild(full: full);
    if (_disposed) return null;
    if (!enabled) {
      _status = LocalSearchStatus.disabled;
      return null;
    }
    if (!built) {
      _status = LocalSearchStatus.error(_buildFailure ?? failMessage);
      return null;
    }
    return _openIndexLocked();
  }

  SearchIndex? _openIndexLocked() {
    final lib = _lib;
    if (lib == null) {
      _status = LocalSearchStatus.error('未找到索引器模块');
      return null;
    }
    _closeIndexLocked();
    final libraryDb =
        SearchService.debugLibraryDbPathOverride ??
        LibraryScanner.defaultDbPath();
    final index = SearchIndex.open(
      SearchService.defaultSearchDbPath(),
      lib: lib,
      libraryDbPath: libraryDb,
    );
    if (index == null) {
      _status = LocalSearchStatus.error('EraStore 索引不可用（缺失或元数据不符）');
      return null;
    }
    // T4.3 §5.5.3：数据包与索引 / 原生库必须同源（只比 id，不在 Dart 重算哈希）。
    // 不一致时不使用该索引（关闭句柄 → 搜索回退 LIKE），并在设置页给出可操作提示。
    final dataPackProblem = _checkDataPackLocked();
    if (dataPackProblem != null) {
      index.close();
      _status = LocalSearchStatus.error(dataPackProblem);
      Log.w('search', '数据包校验失败，索引停用: $dataPackProblem');
      return null;
    }
    _index = index;
    _status = LocalSearchStatus.ready;
    return index;
  }

  /// 数据包一致性检查（T4.3）：Dart 只比 id，不重算哈希。
  ///
  /// 返回 `null` 表示一致 / 无法校验（旧原生库无 `dataPack` 字段：记一条 warn 后放行，
  /// 不阻断既有行为）；否则返回设置页要展示的可操作文案。
  String? _checkDataPackLocked() {
    final override = debugDataPackHealthOverride;
    if (override != null) {
      final payload = override();
      // 无论是否一致都保留载荷：设置页诊断块需要它展示版本 / 数据包状态。
      _healthSnapshot = payload;
      return payload == null ? null : checkDataPackHealth(payload);
    }
    final lib = _lib;
    if (lib == null) return null;
    try {
      final health = lib.health(SearchService.defaultSearchDbPath());
      // 打开 / 校验即缓存健康快照，UI 只读缓存（不在设置页做 IO）。
      _healthSnapshot = health;
      if (health == null) {
        Log.w('search', 'era_search_health 无可用载荷：跳过数据包校验');
        return null;
      }
      return checkDataPackHealth(health);
    } catch (err) {
      _healthSnapshot = null;
      Log.w('search', '数据包校验异常（已忽略）: $err');
      return null;
    }
  }

  /// 在后台 isolate 跑 `era_index_run`；进度经 [progress] 暴露（不阻塞 UI）。
  ///
  /// isolate 入口是 [IndexerLibrary.runInIsolate]（**静态**）：`Isolate.run` 的闭包
  /// 若留在本实例方法内，会经上下文链连带捕获本服务（持有 `_gateTail`（Future）等
  /// 不可发送对象），发送必然失败——注释与成因见该方法。
  ///
  /// 失败原因写入 [_buildFailure]（供 [status] 展示具体原因，而非通用文案）。
  Future<bool> _runBuild({required bool full}) async {
    final lib = _lib;
    final soPath = _soPath;
    if (lib == null || soPath == null) {
      _buildFailure = '索引器模块未加载';
      return false;
    }

    final libraryDb =
        SearchService.debugLibraryDbPathOverride ??
        LibraryScanner.defaultDbPath();
    final searchDb = SearchService.defaultSearchDbPath();
    File(searchDb).parent.createSync(recursive: true);
    final optionsJson = jsonEncode(
      SearchService.buildOptionsMap(
        indexLrc: indexLrc,
        pinyin: pinyin,
        lyricsPinyin: lyricsPinyin,
        romajiLyrics: romajiLyrics,
        initialsLyrics: initialsLyrics,
      ),
    );

    final callable = NativeCallable<Void Function(Pointer<Void>)>.listener(
      _handleProgress,
    );
    _setProgress(null);
    _buildFailure = null;
    try {
      final cb = callable.nativeFunction.cast<Void>();
      final (code, text) = await IndexerLibrary.runInIsolate(
        soPath: soPath,
        dbPath: libraryDb,
        indexPath: searchDb,
        full: full,
        optionsJson: optionsJson,
        onProgress: cb,
      );
      if (_disposed) return false;
      if (code != 0) {
        _buildFailure = _buildErrorMessage(code, text);
        Log.w('search', '索引构建失败（exit=$code）: $text');
        return false;
      }
      lastResult = IndexerRunResult.fromJson(
        jsonDecode(text) as Map<String, dynamic>,
      );
      return true;
    } catch (err) {
      _buildFailure = '$err';
      Log.w('search', '索引构建异常: $err');
      return false;
    } finally {
      callable.close();
      _setProgress(null);
    }
  }

  /// 仅在未关闭时写进度（`dispose` 后 [progress] 已释放，写入会抛）。
  void _setProgress(IndexerProgress? value) {
    if (_disposed || _progressDisposed) return;
    progress.value = value;
  }

  /// 进度回调入口（主 isolate 事件循环执行）：解析 JSON 并释放 C# 内存。
  void _handleProgress(Pointer<Void> ptr) {
    String? text;
    try {
      text = ptr.cast<Utf8>().toDartString();
    } catch (_) {}
    // 句柄内存始终释放（`dispose` 后 `_lib` 仍常驻，避免泄漏）。
    try {
      _lib?.free(ptr);
    } catch (_) {}
    if (text == null || _disposed) return;
    try {
      _setProgress(
        IndexerProgress.fromJson(jsonDecode(text) as Map<String, dynamic>),
      );
    } catch (_) {
      // 进度帧解析失败忽略（不中断构建）
    }
  }
}

/// 构建失败文本：ABI v2 返回错误 JSON 时取 `error.message`，否则用原始文本。
String _buildErrorMessage(int code, String text) {
  try {
    final decoded = jsonDecode(text);
    if (decoded is Map<String, dynamic>) {
      final error = decoded['error'];
      if (error is Map<String, dynamic>) {
        final message = error['message'];
        if (message is String && message.isNotEmpty) return message;
      }
    }
  } catch (_) {
    // 非 JSON：退回原始文本。
  }
  return text.isEmpty ? 'era_index_run 退出码 $code' : text;
}
