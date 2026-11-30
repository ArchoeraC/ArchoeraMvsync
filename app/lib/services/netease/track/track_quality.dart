// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../track.dart';

/// 品质 key → /v5/url 的 quality 参数。
const _kugouQualityParam = <String, String>{
  '128k': '128',
  '320k': '320',
  'flac': 'flac',
  'flac24bit': 'high',
};

/// 音质档位 → 转码 bitrate（对齐规划文档 §5.6 QualityLevel→bitrate 表）。
const qualityBitrate = <String, int>{
  'hi-res': 256000,
  'lossless': 192000,
  'hq': 128000,
  'sq': 96000,
  'lq': 64000,
};

/// 音质档位短码文案。
const qualityLabels = <String, String>{
  'hi-res': 'Hi-Res',
  'lossless': '无损',
  'hq': 'HQ',
  'sq': 'SQ',
  'lq': 'LQ',
};

/// 音频品质信息（流媒体服务器返回，对齐 @shared/types/player Track.quality）。
class TrackQuality {
  const TrackQuality({
    this.sampleRate = 0,
    this.channels = 2,
    this.bitsPerSample = 0,
    this.bitRate = 0,
    this.codec = '',
  });

  final int sampleRate;
  final int channels;
  final int bitsPerSample;
  final int bitRate;
  final String codec;

  Map<String, dynamic> toJson() => {
    'sampleRate': sampleRate,
    'channels': channels,
    'bitsPerSample': bitsPerSample,
    'bitRate': bitRate,
    'codec': codec,
  };

  factory TrackQuality.fromJson(Map<String, dynamic> json) => TrackQuality(
    sampleRate: (json['sampleRate'] as num?)?.toInt() ?? 0,
    channels: (json['channels'] as num?)?.toInt() ?? 2,
    bitsPerSample: (json['bitsPerSample'] as num?)?.toInt() ?? 0,
    bitRate: (json['bitRate'] as num?)?.toInt() ?? 0,
    codec: json['codec']?.toString() ?? '',
  );
}
