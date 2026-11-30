// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../settings_sections.dart';

/// 特别致谢条目（名称 / 许可证 / 链接；点条目复制链接，不打开网页）。
class _ThanksItem {
  const _ThanksItem(this.name, this.license, this.url);

  final String name;
  final String license;
  final String url;
}

const List<_ThanksItem> _kThanksDesign = [
  _ThanksItem(
    'ArchoeraMusic-UI (UI design spec)',
    'MIT (early: AGPL-3.0-or-later)',
    'https://github.com/ArchoeraC/ArchoeraMusic-UI',
  ),
  _ThanksItem(
    'KuGouMusicApi',
    'MIT',
    'https://github.com/MakcRe/KuGouMusicApi',
  ),
  _ThanksItem(
    'NeteaseCloudMusicApi',
    'MIT',
    'https://github.com/Binaryify/NeteaseCloudMusicApi',
  ),
  _ThanksItem(
    'ncm-api-rs',
    'WTFPL',
    'https://github.com/SPlayer-Dev/ncm-api-rs',
  ),
  _ThanksItem(
    'AMLL (Apple Music-like Lyrics)',
    'MIT (legacy)',
    'https://github.com/Steve-xmh/applemusic-like-lyrics',
  ),
];

const List<_ThanksItem> _kThanksCore = [
  _ThanksItem('Flutter', 'BSD-3-Clause', 'https://flutter.dev'),
  _ThanksItem('FFmpeg', 'LGPL-3.0+ / LGPL-2.1+', 'https://ffmpeg.org'),
  _ThanksItem('libopus', 'BSD-3-Clause', 'https://opus-codec.org'),
  _ThanksItem('TagLib', 'LGPL-2.1+ / MPL-1.1', 'https://taglib.org'),
  _ThanksItem(
    'miniaudio',
    'MIT-0 / Public Domain',
    'https://github.com/mackron/miniaudio',
  ),
  _ThanksItem(
    'signalsmith-stretch',
    'MIT',
    'https://github.com/Signalsmith-Audio/signalsmith-stretch',
  ),
  _ThanksItem('SQLite', 'Public Domain', 'https://sqlite.org'),
  _ThanksItem('libcurl', '', 'https://curl.se/libcurl/'),
  _ThanksItem(
    'Rust crypto crates (aes / sha1 / md-5 / num-bigint / getrandom)',
    'MIT OR Apache-2.0',
    'https://crates.io',
  ),
  _ThanksItem('OpenSSL', 'Apache-2.0', 'https://www.openssl.org'),
  _ThanksItem('nlohmann/json', 'MIT', 'https://github.com/nlohmann/json'),
];

const List<_ThanksItem> _kThanksDecoder = [
  _ThanksItem('minimp3', 'CC0-1.0', 'https://github.com/lieff/minimp3'),
  _ThanksItem(
    'stb_vorbis',
    'Public Domain / MIT-0',
    'https://github.com/nothings/stb',
  ),
  _ThanksItem(
    'kissfft',
    'BSD-3-Clause',
    'https://github.com/mborgerding/kissfft',
  ),
  _ThanksItem('WavPack', 'BSD-3-Clause', 'https://www.wavpack.com'),
  _ThanksItem('dsd2pcm', 'BSD', 'https://github.com/Sacred-Cow/dsd2pcm'),
  _ThanksItem(
    'OpenCORE / PV-AMR',
    'Apache-2.0',
    'https://android.googlesource.com/platform/external/opencore',
  ),
];

const List<_ThanksItem> _kThanksIcons = [
  _ThanksItem(
    'MingCute Icons',
    'Apache-2.0',
    'https://github.com/mingcute-design/mingcute-icons',
  ),
  _ThanksItem('Tabler Icons', 'MIT', 'https://tabler.io/icons'),
  _ThanksItem('Lucide', 'ISC', 'https://lucide.dev'),
];
