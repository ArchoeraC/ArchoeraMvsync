// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../qqmusic_api.dart';

/// 播放 URL（GetVkey 直链 + 音质降级）。
mixin _QqPlaybackMixin on _QqMusicApiBase {
  /// 解析 QM 曲目可播放 URL。
  ///
  /// [quality] 为档位（lq/sq/hq/lossless/hi-res），缺省 hq；解析内部按
  /// 高→低顺位自动降级。访客可播免费曲；VIP/无版权按接口语义抛
  /// [QqApiException]（message 走既有 error 呈现，明确"需登录/会员"）。
  Future<String?> resolvePlayUrl(Track track, {String quality = 'hq'}) async {
    final q = track.qqmusic;
    final mid = q?.mid.isNotEmpty == true
        ? q!.mid
        : (track.id.isNotEmpty ? track.id : null);
    if (mid == null) {
      throw QqApiException('QM：缺少 songmid，无法解析播放链接');
    }
    final body = await qmCall('song_url', {
      'mid': mid,
      'mediaMid': q?.mediaMid ?? '',
      'level': quality,
    });
    if (body is! Map) throw QqApiException('QM：播放链接解析失败');
    if (body['code'] != 200) {
      final msg = body['message']?.toString();
      throw QqApiException(
        msg?.isNotEmpty == true ? 'QM：$msg' : 'QM：未能获取可播放链接',
      );
    }
    final data = body['data'];
    if (data is List && data.isNotEmpty) {
      final first = data.first;
      if (first is Map) {
        final url = first['url']?.toString() ?? '';
        if (url.isNotEmpty) return url;
      }
    }
    throw QqApiException('QM：未能获取可播放链接（可能需要登录/VIP 或无版权）');
  }
}
