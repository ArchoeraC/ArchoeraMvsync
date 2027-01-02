// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 启动期无状态辅助：locale / 日志级别 / 全局 UA / 深链参数判定 / 首帧渲染尺寸日志。
///
/// 只被 `startup_phases.dart` 的阶段函数复用；独立成文件是为了让阶段文件只保留
/// 「顺序与条件」，把平台细节留在同一层。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../services/log/log.dart';
import '../../stores/app_prefs.dart';
import '../../widgets/list/cover_image.dart';

/// 启动门（提权 / 已有实例）可用的 locale：设置优先，否则跟随系统。
Locale startupLocale(AppPrefs prefs) {
  final configured = prefs.locale;
  final raw = (configured != null && configured.isNotEmpty)
      ? configured
      : Platform.localeName;
  final parts = raw.replaceAll('-', '_').split('_');
  return parts.length >= 2 ? Locale(parts[0], parts[1]) : Locale(parts[0]);
}

/// 读取 `ARCHOERA_LOG_LEVEL`（debug/info/warn/error/fatal），非法/缺省为 info。
LogLevel logLevelFromEnv() {
  final raw = Platform.environment['ARCHOERA_LOG_LEVEL']?.toLowerCase().trim();
  return switch (raw) {
    'debug' => LogLevel.debug,
    'warn' || 'warning' => LogLevel.warn,
    'error' => LogLevel.error,
    'fatal' => LogLevel.fatal,
    _ => LogLevel.info,
  };
}

/// 是否是本应用接受的深链参数（仅 `archoera://`；其它 scheme 一律忽略）。
bool isDeepLinkArg(String arg) {
  return arg.toLowerCase().startsWith('archoera://');
}

/// 让所有 HttpClient（含 Flutter Image.network 共享 client）默认携带浏览器 UA
/// （第三方 CDN 需要）。第三方源的请求在其请求处另行附加客户端标识。
class BrowserUserAgentOverrides extends HttpOverrides {
  BrowserUserAgentOverrides();

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.userAgent = coverUserAgent;
    return client;
  }
}

/// 记录引擎侧的缩放与尺寸（首帧后调用一次）。
///
/// 用途：Linux 分数缩放（1.25x / 1.2x）下 GTK3 只报整数缩放，Flutter 嵌入层
/// 用 `gtk_widget_get_scale_factor()` 取 DPR，于是「桌面 1.2x、应用内 1.0x」。
/// 这条日志把 DPR / 物理尺寸 / 逻辑尺寸并排打出来，便于确认是否命中该边界。
void logRenderScale() {
  final views = WidgetsBinding.instance.platformDispatcher.views;
  if (views.isEmpty) return;
  final view = views.first;
  final physical = view.physicalSize;
  final dpr = view.devicePixelRatio;
  final logical = dpr > 0 ? physical / dpr : physical;
  Log.i(
    'startup',
    'render size: DPR=${dpr.toStringAsFixed(3)} '
        'physical=${physical.width.round()}x${physical.height.round()} '
        'logical=${logical.width.round()}x${logical.height.round()}',
  );
}
