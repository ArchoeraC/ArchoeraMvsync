// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 云盘上传 - 提交歌曲信息（对齐 cloud_upload_info.ts）
library;

import '../core/option.dart';
import '../core/types.dart';
import '../../../l10n/l10n.dart' show currentL10n;

NeteaseModule nmCloudUploadInfo = (query, request) {
  final data = <String, dynamic>{
    'md5': query['md5'],
    'songid': query['songid'],
    'filename': query['filename'],
    'song': query['song'],
    'album': query['album'] ?? currentL10n().commonUnknownAlbum,
    'artist': query['artist'] ?? currentL10n().commonUnknownArtist,
    'bitrate': '999000',
    'resourceId': query['resourceId'],
  };
  return request('/api/upload/cloud/info/v2', data, nmCreateOption(query));
};
