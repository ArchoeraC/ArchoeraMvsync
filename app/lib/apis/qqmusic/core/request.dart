// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// QM 请求层——对齐 apis/qqmusic/core/request.ts。
///
/// - 统一走 u.y.qq.com/cgi-bin/musicu.fcg 的 `{ comm, request: {module, method, param} }` 协议
/// - 首次请求前先调 music.getSession.session 拿 uid/sid/userip，缓存 1 小时
/// - 无加密：API 本身明文 JSON POST，靠设备身份伪装客户端
///   （`core/device.dart` 持久化 GUID/QIMEI，`core/qimei.dart` 注册 q36）
/// - 登录态：Cookie（qm_keyst / qm_str_musicid / p_skey 等）经宿主
///   [getRuntime().sessionStore]（平台键 'qqmusic'）持久化，请求自动注入
/// - 登出 / 登录变更会使匿名 session 失效（避免跨账号复用）
///
/// **风控策略**（2026-11 优化）：
/// - 所有出站统一过 [qmPaced] 节奏闸门（限并发 3、最小间隔 150ms）；
/// - 重试只对传输级瞬时错误生效，且**总次数收窄到 1 次**（旧实现每次业务
///   失败最多打 3 次，叠加上层重试可达 9 次，实测足以触发 `inner=2001`）；
/// - 命中风控 → 记 [qmNoteRisk] 全局冷却（60s 起指数退避），冷却期直接失败
///   不联网。
library;

import 'dart:convert';
import 'dart:io';

import '../../runtime.dart';
import '../../../l10n/l10n.dart' show currentL10n;
import 'config.dart';
import 'credential.dart';
import 'device.dart';
import 'pacing.dart';
import 'qimei.dart';

part 'request/errors.dart';
part 'request/session.dart';
part 'request/transport.dart';
part 'request/credential_refresh.dart';
part 'request/send.dart';
