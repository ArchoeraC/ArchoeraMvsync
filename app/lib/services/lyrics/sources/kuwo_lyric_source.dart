// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// KW 歌词来源（薄适配：Track → `apis/kuwo` 的 `newlyric.lrc`）。
///
/// 与其它源不同，KW 的歌词接口按 rid **直取**，返回的是自描述头 + XOR +
/// zlib + GBK 的自研载荷（解码在 `apis/kuwo/core/lyric.dart`），因此这里只做
/// 「取回 → 转 [LyricMatchResult]」。格式统一标 `lrc`：逐字时间编码在
/// `<start,duration>` 标记里，交给通用 LRC 解码即可。
library;

import '../../../apis/lyric/types.dart';
import '../../kuwo/kuwo_api.dart' show kwDecodeLyricForTrack;
import '../engine/lyric_source.dart';

export '../../kuwo/kuwo_api.dart' show kwDecodeLyricForTrack;

class KuwoLyricSource implements LyricSource {
  const KuwoLyricSource();

  @override
  String get id => 'kuwo';

  @override
  bool get online => true;

  @override
  bool get plainTextFallback => false;

  @override
  Future<LyricMatchResult?> fetch(LyricRequest request) =>
      kwDecodeLyricForTrack(
        request.track,
        trackId: request.trackId,
        preferRich: request.preferRich,
      );
}
