// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../kugou_request.dart';

/// 主搜索（带封面）：mobilecdn 的 /api/v3/search/song，公网无鉴权
const kgMobilecdnUrl = 'http://mobilecdn.kugou.com/api/v3/search/song';

/// 热搜：mobilecdn 的 /api/v3/search/hot，公网无鉴权
const kgSearchHotUrl = 'http://mobilecdn.kugou.com/api/v3/search/hot';

/// 歌单信息：mobilecdn 的 /api/v3/special/info，公网无鉴权。
///
/// 用于把搜索结果里的数字 `specialid` 换成公开歌单接口需要的
/// `global_specialid`（`collection_<n>_<n>_<n>_<n>`）；数字 id 直接传给
/// `/pubsongs/v2/get_other_list_file_nofilt` 会得到
/// `error_code=20010 invalid param`。
const kgSpecialInfoUrl = 'http://mobilecdn.kugou.com/api/v3/special/info';

/// 专辑歌曲：mobilecdn 的 /api/v3/album/song，公网无鉴权。
///
/// 网关 `/v1/album_audio/lite` 在未登录 / 部分设备上会返回
/// `error_code=20010 invalid param`；该通道作为兜底（对齐 baka 插件）。
const kgAlbumSongUrl = 'http://mobilecdn.kugou.com/api/v3/album/song';

/// 兜底搜索：songsearch.kugou.com（无封面）
const kgSearchUrl = 'https://songsearch.kugou.com/song_search_v2';

/// 设备注册：拿真实 dfid（v5/url 前置条件）。
///
/// 2026-10 上游 `1c73c64` 将 v2 升级为 v3（`/register/dev` 获取失败修复），
/// v2 会频繁返回空 dfid，进而让客户端不断换设备重试，触发风控。
const kgRegisterUrl = 'https://userservice.kugou.com/risk/v3/r_register_dev';

/// 取歌曲 URL（签名 + key）
const kgSongUrl = 'https://gateway.kugou.com/v5/url';

/// 扫码登录：二维码 key 生成（web 签名）
const kgQrKeyUrl = 'https://login-user.kugou.com/v2/qrcode';

/// 扫码登录：轮询扫码状态（web 签名；status=4 时返回 token/userid）
const kgQrCheckUrl = 'https://login-user.kugou.com/v2/get_userinfo_qrcode';

/// 扫码登录页（拼上 qrcode=key 后用 qr 库生成二维码图）
const kgQrLoginPage = 'https://h5.kugou.com/apps/loginQRCode/html/index.html';

/// 歌词搜索/下载接口
const kgLyricSearchUrl = 'http://lyrics.kugou.com/search';
const kgLyricDownloadUrl = 'http://lyrics.kugou.com/download';

/// 歌词接口需要的伪装 headers（来自 KuGou2012 PC 客户端）
const kgLyricHeaders = <String, String>{
  'KG-RC': '1',
  'KG-THash': 'expand_search_manager.cpp:852736169:451',
  'User-Agent': 'KuGou2012-9020-ExpandSearchManager',
};

/// android 客户端 UA（对齐 KuGouMusicApi request.js）
const kgAndroidUa = 'Android15-1070-11083-46-0-DiscoveryDRADProtocol-wifi';

/// 概念版 lite 的 gitversion（验证码登录 t1/t2 设备信封的一部分）。
const kgLiteGitVersion = '5f0b7c4';

/// v5/url 基础请求参数（对齐 KuGouMusicApi module/song_url.js）。
///
/// 注意：取流接口的 `clientver` 上游固定为 11430（比 lite 默认 11440 旧），
/// 与 `version` 一致；沿用 11440 会与官方 lite 客户端参数对不上。
const kgSongUrlBase = <String, dynamic>{
  'album_id': 0,
  'area_code': 1,
  'ssa_flag': 'is_fromtrack',
  'version': 11430,
  'page_id': 967177915,
  'album_audio_id': 0,
  'behavior': 'play',
  'pid': 411,
  'cmd': 26,
  'pidversion': 3001,
  'IsFreePart': 0,
  'ppage_id': '356753938,823673182,967485191',
  'cdnBackup': 1,
  'module': '',
  'clientver': 11430,
};
