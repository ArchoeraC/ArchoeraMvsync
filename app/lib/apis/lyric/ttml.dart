// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// AMLL TTML DB 抓取（对齐 apis/common/lyric/ttml.ts）。
///
/// - 用户配置的 URL 模板含 %p（平台目录）和 %s（id）：`%p` 由调用方传入
///   （音源注册表给出：NCM `ncm-lyrics` / QM `qq-lyrics`），`%s` 为候选 id
///   （QM 的 mid 或数字 id 都可能命中，由调用方传入候选列表）
/// - 8s 超时，dart:io HttpClient
/// - inflight Map 做并发去重：同 (platform, id) 的并发抓取共享同一个 Future，
///   后端 prefetchTTML 提前发出的请求和渲染端 fetchTTMLOverlay 的请求会合并
/// - 缓存策略见 LyricTtmlCacheStore：正缓存永久 / 负缓存 72h
library;

import 'dart:convert';
import 'dart:io';

import '../logger.dart';
import '../runtime.dart';

typedef TtmlPlatform = String; // 'netease' | 'qqmusic'

const int _timeoutMs = 8000;

/// AMLL DB 默认模板（与 `defaultAmllDbServer` 一致；宿主未写入设置键时
/// 声部元数据抓取仍可用）。
const String defaultAmllDbTemplate = 'https://amlldb.bikonoo.com/%p/%s.ttml';

final Map<String, Future<String?>> _inflight = {};

/// 真正发起一次抓取，处理缓存读写、URL 拼装、错误分类。
///
/// [ignoreEnabled] 供对唱声部元数据抓取使用：TTML 覆盖歌词开关关闭时
/// 不替换歌词，但歌词里的 `ttm:agent` 仍可作为对唱左右归属的权威数据。
Future<String?> _doFetch(
  String platform,
  String id,
  String path, {
  bool ignoreEnabled = false,
}) async {
  // 开关关闭时短路，让预热调用零成本
  if (!ignoreEnabled &&
      getRuntime().getSetting('lyric.enableOnlineTTMLLyric') != true) {
    return null;
  }

  final cached = getRuntime().lyricTtmlCache.get(platform, id);
  if (cached != lyricTtmlMiss) return cached as String?;

  final tmpl = getRuntime().getSetting('lyric.amllDbServer');
  final template =
      (tmpl is String && tmpl.contains('%p') && tmpl.contains('%s'))
      ? tmpl
      : defaultAmllDbTemplate;
  final url = template
      .replaceAll('%p', path)
      .replaceAll('%s', Uri.encodeComponent(id));

  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: _timeoutMs);
  try {
    final req = await client.getUrl(Uri.parse(url));
    final res = await req.close().timeout(const Duration(seconds: _timeoutMs));
    if (res.statusCode == 200) {
      final content = await res.transform(utf8.decoder).join();
      // 接口偶尔会返回 200 但 body 为空，按负缓存处理
      if (content.trim().isEmpty) {
        getRuntime().lyricTtmlCache.set(platform, id, null);
        return null;
      }
      getRuntime().lyricTtmlCache.set(platform, id, content);
      return content;
    }
    if (res.statusCode == 404) {
      getRuntime().lyricTtmlCache.set(platform, id, null);
      return null;
    }
    // 其它状态码（5xx 等）不写缓存，下次重试
    coreLog.warn('[ttml] $platform:$id HTTP ${res.statusCode}');
    return null;
  } catch (err) {
    coreLog.warn('[ttml] $platform:$id fetch failed: $err');
    return null;
  } finally {
    client.close();
  }
}

/// 单 id 抓取 + inflight 去重，仅内部使用。
///
/// 注意：`whenComplete` 回调**不能返回** `_inflight.remove` 的结果——该值是
/// 本 promise 自身，回调返回 Future 会让 whenComplete 等待自己而永久挂起。
Future<String?> _fetchOne(
  String platform,
  String id,
  String path, {
  bool ignoreEnabled = false,
}) {
  // 开关关闭时的预热会直接返回 null；与忽略开关的声部抓取分开去重，
  // 避免共享到那条短路的空 Future。
  final key = '${ignoreEnabled ? 'role' : 'overlay'}:$platform:$id';
  final existing = _inflight[key];
  if (existing != null) return existing;
  final promise = _doFetch(platform, id, path, ignoreEnabled: ignoreEnabled)
      .whenComplete(() {
        _inflight.remove(key);
      });
  _inflight[key] = promise;
  return promise;
}

/// 依次尝试多个候选 id，命中即停。
/// - NCM 通常只传 [id]
/// - QM 传 [mid, id]：AMLL DB 里两种 key 都可能存在，逐一回落
/// 失败的 id 会被写入负缓存，后续重试零网络。
Future<String?> fetchTTML(
  String platform,
  List<String> ids, {
  required String path,
  bool ignoreEnabled = false,
}) async {
  for (final id in ids) {
    if (id.isEmpty) continue;
    final result = await _fetchOne(
      platform,
      id,
      path,
      ignoreEnabled: ignoreEnabled,
    );
    if (result != null) return result;
  }
  return null;
}

/// 声部元数据抓取：不受「在线 TTML 歌词覆盖」开关限制，模板缺省回落
/// [defaultAmllDbTemplate]；命中后同样写入 `LyricTtmlCacheStore`，调用方
/// 只抽取 `ttm:agent` 声部并继续展示平台歌词（不覆盖翻译 / 逐字格式）。
Future<String?> fetchTTMLRoles(
  String platform,
  List<String> ids, {
  required String path,
}) => fetchTTML(platform, ids, path: path, ignoreEnabled: true);

/// 预热抓取：在 id 已确定的最早瞬间发出 TTML 请求。
/// 渲染端后续的 fetchTTMLOverlay 调用会通过 inflight Map 复用同一个 Future。
///
/// [path] 为 AMLL DB 平台目录（由音源注册表给出：NT `ncm-lyrics` /
/// QM `qq-lyrics`）。
void prefetchTTML(String platform, List<String> ids, {required String path}) {
  // ignore: unawaited_futures
  fetchTTML(platform, ids, path: path);
}

/// 渲染端消费入口：取 AMLL DB TTML 覆盖歌词文本（未命中返回 null）。
///
/// 与 [prefetchTTML] 共享 inflight Future，因此与平台歌词请求并行发起的
/// 预热请求会被直接复用，不产生第二次网络往返。
Future<String?> fetchTTMLOverlay(
  String platform,
  List<String> ids, {
  required String path,
}) => fetchTTML(platform, ids, path: path);
