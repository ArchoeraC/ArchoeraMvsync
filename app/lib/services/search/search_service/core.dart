// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../search_service.dart';

/// 服务状态、对外只读视图与跨组共享原语（构建门 / 模块加载 / 连接关闭）。
///
/// 其余 part 组（build / query / lifecycle）都以本 mixin 为 `on` 约束，故其中
/// 承载的字段与方法可被各组直接访问；本 mixin 自身不依赖任何组。
mixin _SearchServiceCore {
  /// 构建进度（主 isolate 消费；无进行中构建时为 null）。
  ///
  /// 非 `final`：便于测试重置（见 [debugReset]）后重新绑定监听。生产代码
  /// 只读访问，不重新赋值。
  ValueNotifier<IndexerProgress?> progress = ValueNotifier<IndexerProgress?>(
    null,
  );

  IndexerLibrary? _lib;
  String? _soPath;
  SearchIndex? _index;
  bool _disposed = false;
  bool _progressDisposed = false;

  // ------------------------------------------------------- 构建门（build gate）

  /// 门尾：所有经门的关键段串行链在其后。**永不携带错误**（见 [_serialize]）。
  Future<void> _gateTail = Future<void>.value();

  /// 门内「已排队 + 执行中」的关键段数量。>0 即门被占用（构建/重开/删除）。
  int _gateOccupancy = 0;

  bool get _gateBusy => _gateOccupancy > 0;

  /// 把 [action] 排入构建门，严格串行执行并返回其结果。
  ///
  /// FIFO：后到者链在前一关键段完成之后；**不并发、不丢弃**。
  /// [action] **不得**调用任何会再次取门的公开方法（否则自锁）——内部关键段
  /// （`_buildAndOpenLocked` / 删除逻辑）只使用无门私有原语。
  Future<T> _serialize<T>(Future<T> Function() action) {
    _gateOccupancy++;
    final previous = _gateTail;
    final result = previous.then((_) => action());
    // 门尾吞掉错误：门链本身不会因单段失败而断裂；占用计数在段结束后回落。
    _gateTail = result.then<void>((_) {}, onError: (_) {}).whenComplete(() {
      _gateOccupancy--;
    });
    return result;
  }

  /// 测试接缝：非空时 [reindex] 直接委托之（**不触碰 FFI / search.db**）。
  ///
  /// 单测用它验证「`.lrc` 子开关切换 → 触发增量重建」的接线，避免真实原生调用。
  @visibleForTesting
  Future<void> Function()? debugReindexOverride;

  /// 测试接缝：非空时替代 [ensureIndex] / [rebuild] / [reindex] 的**真实构建 +
  /// 开库**关键段（仍在构建门内被调用，故可用于验证串行化）。返回就绪索引
  /// （测试可返回 null，不触碰 FFI / search.db）。
  @visibleForTesting
  Future<SearchIndex?> Function({required bool full})? debugBuildExecutor;

  /// 测试接缝：非空时 [cancel] 委托之（**不触碰 FFI**），供单测验证
  /// 「关闭总开关 → 取消在途构建」的接线。
  @visibleForTesting
  bool Function()? debugCancelOverride;

  /// 测试接缝：非空时用这个假 health 载荷替代 `era_search_health`（T4.3）。
  /// 供单测验证「数据包不一致 → 设置页可操作提示」的接线，不触碰原生库。
  @visibleForTesting
  Map<String, dynamic>? Function()? debugDataPackHealthOverride;

  /// 启动预构建是否已触发（幂等门：仅首次 [warmUpOnStartup] 真正生效）。
  bool _startupWarmUpTriggered = false;

  LocalSearchStatus _status = LocalSearchStatus.disabled;
  LocalSearchStatus get status => _status;

  /// 最近一次构建结果摘要（诊断 / 设置页展示用）。
  IndexerRunResult? lastResult;

  /// 最近一次 `era_search_health` 的原始载荷（设置页诊断块的数据来源）。
  ///
  /// 在索引打开 / 数据包校验时填充（[_checkDataPackLocked]），**UI 线程只读缓存**，
  /// 不在 `build` 里发起 FFI / IO。未就绪或调用失败时为 null。
  Map<String, dynamic>? _healthSnapshot;

  /// 健康快照（只读；可为 null）。供 `SearchIndexDiagnostics.fromHealth` 解析。
  Map<String, dynamic>? get healthSnapshot => _healthSnapshot;

  /// 最近一次构建失败的**具体**原因（`era_index_run` 退出信息 / isolate 异常文本）；
  /// 未构建或成功时为 null。
  ///
  /// 由 [_buildAndOpenLocked] 转述进 [status]（error 态的 `message`），使设置页
  /// 显示具体原因（如「源曲库不存在: …」）而非通用文案。
  String? _buildFailure;

  /// 总开关是否开启（默认 false；关闭时整套能力零成本）。
  bool get enabled => appPrefsSnapshot?.enableLocalSearchIndex ?? false;

  /// 只读索引是否**已打开且可用**（schema 版本匹配、未关闭）。
  ///
  /// 用于「曲库变更后是否需要让索引收敛」的判定：已就绪说明查询会走索引（不再回退
  /// `LIKE`），此时曲库变了就必须增量收敛，否则新曲目搜不到；未就绪时首次构建
  /// （[ensureIndex] / 启动预构建）本就基于最新曲库，无需在扫描后抢占资源。
  bool get indexReady => _index?.available ?? false;

  /// `.lrc` 侧车歌词子开关（仅总开关开启时才有意义）。
  bool get indexLrc => appPrefsSnapshot?.indexLrc ?? false;

  /// 元数据拼音子开关（默认关；仅总开关开启时才有意义）。
  bool get pinyin => appPrefsSnapshot?.pinyin ?? false;

  /// 歌词拼音子开关（默认关；独立于元数据拼音）。
  bool get lyricsPinyin => appPrefsSnapshot?.lyricsPinyin ?? false;

  /// 歌词罗马音生成子开关（仅总开关开启时才有意义；T2-9）。
  bool get romajiLyrics => appPrefsSnapshot?.romajiLyrics ?? false;

  /// 歌词首字母列子开关（仅总开关开启时才有意义；T3.4 V4，默认关）。
  bool get initialsLyrics => appPrefsSnapshot?.initialsLyrics ?? false;

  IndexerLibrary? _ensureLib() {
    if (_disposed) return null;
    final existing = _lib;
    if (existing != null) return existing;
    try {
      _soPath ??= IndexerLibrary.resolveSoPath();
      final lib = IndexerLibrary.load(soPath: _soPath);
      _lib = lib;
      return lib;
    } catch (err) {
      Log.w('search', 'loading indexer module failed: $err');
      return null;
    }
  }

  void _closeIndexLocked() {
    _index?.close();
    _index = null;
    // 查询句柄由 [SearchIndex.close]（→ `era_search_close`）释放：重建 / 删除 /
    // 关闭前必须显式关闭，否则 Windows 上残留句柄会阻塞 search.db 的替换。
  }

  /// 释放只读连接、清空健康快照并把状态置回未启用。
  ///
  /// `deactivate` / `deleteIndex` / `dispose` 都做同一组状态迁移，只是
  /// 「是否删除派生文件 / 是否标记已释放」不同；抽成单一来源，避免某处漏关
  /// 句柄（Windows 上残留只读句柄会阻塞索引目录替换）。
  void _releaseConnectionLocked() {
    _closeIndexLocked();
    _healthSnapshot = null;
    _status = LocalSearchStatus.disabled;
  }

  /// 当前**源曲库**（`library.db`）路径：测试覆盖优先，其次扫描器真值库。
  ///
  /// 构建 / 开库 / 降级检索 / 结果装饰读的都是同一份源库；覆盖解析只此一处，
  /// 任一入口漏用都会读向用户真实曲库（单测与非预期 IO 的隐患）。
  String _libraryDbPath() =>
      SearchService.debugLibraryDbPathOverride ??
      LibraryScanner.defaultDbPath();

  /// 「已释放 / 总开关断开」早退门：置未启用状态并返回 true。
  ///
  /// 只用于需要把 disabled 写回状态的入口（[ensureIndex] 的门外 / 门内两层）；
  /// `rebuild` / `reindex` 是显式动作，关闭时有意**不改状态**，故不用它。
  bool _abortIfInactive() {
    if (_disposed) return true;
    if (enabled) return false;
    _status = LocalSearchStatus.disabled;
    return true;
  }
}
