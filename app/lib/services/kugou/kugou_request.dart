// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// KG 请求层（Dart 移植）
///
/// 对齐 apis/kugou/core/request.ts + KuGouMusicApi util/request.js：
/// - 搜索/歌词接口无鉴权（mobilecdn 需 http，证书是共享 CDN 的）
/// - 取 URL 需先 /register/dev 拿真实 dfid，再带 android 签名访问
///   gateway.kugou.com/v5/url
///
/// 成功码约定不统一：songsearch/mobilecdn 用 error_code=0，lyrics 用
/// error_code=200；v5/url 用 status=1。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../apis/kugou/core/device_profile.dart';
import '../../l10n/l10n.dart' show currentL10n;
import 'kugou_crypto.dart';

part 'request/kg_urls.dart';
part 'request/kg_http.dart';
part 'request/kg_gateway.dart';
part 'request/kg_account.dart';
part 'request/kg_login.dart';
part 'request/kg_device.dart';
part 'request/kg_comments.dart';
