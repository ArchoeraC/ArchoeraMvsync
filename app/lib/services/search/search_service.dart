// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show ValueNotifier, visibleForTesting;

import '../../stores/app_prefs.dart';
import '../../l10n/l10n.dart' show currentL10n;
import '../log/log.dart';
import '../scanner/library_scanner.dart';
import 'data_pack_check.dart';
import 'indexer_ffi.dart';
import 'query_log.dart';
import 'query_log_file.dart';
import 'search_index.dart';
import 'search_models.dart';
import 'search_wire.dart';

part 'search_service/core.dart';
part 'search_service/build.dart';
part 'search_service/query.dart';
part 'search_service/lifecycle.dart';

/// 本地曲库搜索索引服务（单例编排器，**总开关门控**）。
///
/// 设计文档 `docs/archive/local-search-index-plan.md` §2.4 / §9.3：
///   - 总开关 `enableLocalSearchIndex` **默认关**；关闭时**不解析 / 不加载**
///     indexer 模块、**不建库**、**不查询**，[search] 直接返回 null（调用方
///     回退现有 `LIKE`），零成本；
///   - 开启时按需加载 indexer（NativeAOT 常驻、不 unload），`search.db` 缺失或
///     schema 版本不符时在**后台 isolate** 跑 `era_index_run`（全量 / 增量），
///     完成后以只读连接打开 [SearchIndex]；
///   - 任何失败（模块缺失 / 构建失败 / 查询异常）都降级为返回 null，**绝不抛到
///     UI**（索引是派生数据，可随时重建）。
///
/// **构建串行化（build gate）**：`rebuild` / `reindex` / `deleteIndex` 以及
/// [ensureIndex] 的「构建 + 重开」关键段都是**互斥**的——全部经单一异步门
/// [_serialize] 排队，后到者等待而非并发执行。并发调用 NativeAOT `era_index_run`
/// （同一 `search.db` / `-wal` / `-shm`）会互相破坏，故必须串行。
/// 该门只是 Dart 侧 `Future` 链式串行（不是内核等待式竞态判定），门内**绝不**
/// 调用会再次取门的公开方法，避免自锁。
///
/// 路径：索引目录 = `<数据目录>/database/search.era/`（`search.db` 仅作目录锚点）；`library.db` 走
/// [LibraryScanner.defaultDbPath]（与 scanner 同一真值库）。
///
/// 实现按职责拆在同库 part 中（`search_service/`）：状态与门原语在 `core`，
/// 构建 / 重开在 `build`，查询 / 降级检索在 `query`，生命周期与诊断在
/// `lifecycle`。
class SearchService
    with _SearchServiceCore, _SearchBuild, _SearchQuery, _SearchLifecycle {
  SearchService._();

  /// 全局单例（进程内一个 indexer 句柄 / 一份只读连接）。
  static final SearchService instance = SearchService._();

  /// 索引目录锚点（与 `library.db` 同目录；实际数据在 `search.era/`）。
  static String defaultSearchDbPath() {
    final override = debugSearchDbPathOverride;
    if (override != null && override.isNotEmpty) return override;
    return '${LibraryScanner.defaultDataDir()}/database/search.db';
  }

  /// 测试接缝：非空时覆盖 [defaultSearchDbPath]（让单测不触碰真实数据目录）。
  @visibleForTesting
  static String? debugSearchDbPathOverride;

  /// 测试接缝：非空时覆盖**源曲库**（`library.db`）路径（见 [LibraryScanner.defaultDbPath]）。
  ///
  /// 「真实构建路径」的单测需要它，否则会去索引用户真实曲库（慢且会写真实
  /// `search.db`）。生产恒为 null。
  @visibleForTesting
  static String? debugLibraryDbPathOverride;

  /// 构建期传给索引器的 `options_json`（纯函数，供单测断言接线）。
  ///
  /// 键名与 FFI 解析一致：`initialsLyrics` 为 T3.4 V4 新增（缺省 false）。
  @visibleForTesting
  static Map<String, dynamic> buildOptionsMap({
    required bool indexLrc,
    required bool pinyin,
    required bool lyricsPinyin,
    required bool romajiLyrics,
    required bool initialsLyrics,
  }) => {
    'index_lrc': indexLrc,
    'pinyin': pinyin,
    'lyrics_pinyin': lyricsPinyin,
    'romaji_lyrics': romajiLyrics,
    'initialsLyrics': initialsLyrics,
  };
}
