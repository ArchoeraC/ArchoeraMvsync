// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 单曲播放的统一入口：解析（可选预处理）并按需播放。
///
/// 各页面 / 弹窗原本重复了「preparePlay（分P / 身份补齐）→
/// resolvePlayUrl(hq) → 空 URL / 异常提示 → playNow」四步；本文件把**不变部分**
/// 收敛到这里，页面只负责 loading 状态与 toast 文案。
///
/// 既有差异以参数表达（不改变用户可见行为）：
/// - [resolveTrackPlay.prepare]：是否调用 `preparePlay`（搜索页 / 曲目列表弹窗
///   需要；我喜欢 / 历史不需要）；
/// - [resolveTrackPlay.rejectEmptyUrl]：空串是否视为「无可用播放源」（搜索页只判
///   null）；
/// - [resolveTrackPlay.play]：解析后是否由本函数直接 `playNow`（搜索页在后台完整
///   转码，故传 false）。
library;

import 'package:flutter/widgets.dart' show BuildContext;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../netease/track.dart';
import '../source/source_platform.dart';
import 'playback_notifier.dart';

/// 单曲播放结果（页面据此决定 toast 与 loading 收尾）。
sealed class TrackPlayResult {
  const TrackPlayResult();
}

/// 已解析出可播放 URL；[resolveTrackPlay.play] 为 true 时 `playNow` 已发起。
final class TrackPlayReady extends TrackPlayResult {
  const TrackPlayReady({required this.track, required this.url});

  /// 预处理后的曲目（`preparePlay` 可能补齐身份 / 分P）。
  final Track track;

  /// 可播放 URL。
  final String url;
}

/// 无可播放源：解析结果为 null，或按 [resolveTrackPlay.rejectEmptyUrl] 判定的空串。
final class TrackPlayNoSource extends TrackPlayResult {
  const TrackPlayNoSource();
}

/// 未开始播放：用户取消分P选择，或页面在异步等待期间已卸载。
final class TrackPlayCancelled extends TrackPlayResult {
  const TrackPlayCancelled();
}

/// 解析 / 播放异常；[error] 供页面按既有文案提示。
final class TrackPlayFailed extends TrackPlayResult {
  const TrackPlayFailed(this.error);

  final Object error;
}

/// 解析并按需播放 [track]。
///
/// - [prepare]：播放前调用音源 `preparePlay`（B 站分P / 身份补齐）；
/// - [rejectEmptyUrl]：空串是否算「无可用播放源」；
/// - [play]：为 true 时 `playNow` 在此 `await`（异常归入 [TrackPlayFailed]）；
///   为 false 时仅返回 [TrackPlayReady]，由调用方自行播放（可后台执行）。
Future<TrackPlayResult> resolveTrackPlay(
  BuildContext context,
  WidgetRef ref,
  Track track, {
  bool prepare = false,
  bool rejectEmptyUrl = true,
  bool play = true,
}) async {
  try {
    var current = track;
    if (prepare) {
      final prepared = await sourcePlatform(current.source)
          .preparePlay(context, ref, current);
      if (!context.mounted || prepared == null) {
        return const TrackPlayCancelled();
      }
      current = prepared;
    }
    final String? url = await sourcePlatform(current.source)
        .resolvePlayUrl(ref, current, quality: 'hq');
    if (!context.mounted) return const TrackPlayCancelled();
    if (url == null || (rejectEmptyUrl && url.isEmpty)) {
      return const TrackPlayNoSource();
    }
    if (play) {
      await ref
          .read(playbackProvider.notifier)
          .playNow(current, resolvedUrl: url);
    }
    return TrackPlayReady(track: current, url: url);
  } catch (e) {
    return TrackPlayFailed(e);
  }
}
