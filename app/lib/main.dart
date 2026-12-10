// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'app/startup/startup_phases.dart';

/// ArchoeraMvsync — 应用入口。
///
/// 职责：装配 + 按固定顺序执行启动阶段（阶段实现与顺序契约见
/// `app/startup/startup_phases.dart`）：preflight → logging → capabilities →
/// elevation → single_instance → window → native_runtime → vault → runtime → ui。
///
/// 宿主运行时注入（账号会话经凭据保险库
/// vault 加密落盘，登录态跨重启保留；vault 不可用时降级内存并告警）
/// + 窗口/托盘后台常驻。播放链路由 C 引擎内置 miniaudio 承担
/// （无 libmpv/media_kit 依赖）。
Future<void> main(List<String> args) async {
  // 说明：CLI（`archoerashell`）由各平台 runner 在 Flutter 初始化前拦截
  // `archoera_mvsync archoerashell …` 子命令（见 app/core/shell）；Windows 转交
  // 同目录的 `archoerashell.exe`，不经过本 Dart 入口（Dart 版 CLI 已删除）。

  // preflight：Flutter binding / 水印锚点 / 数据目录 / 偏好。
  final prefs = await initHostEnvironment();
  // 统一日志 / 崩溃捕获 / 未捕获异常纳入日志。
  initLogging(prefs);
  // 平台能力（单实例 / 窗口 / 深链 / 托盘）。
  final platformCaps = resolvePlatformCapabilities();
  // 提权防呆门：拒绝时本阶段已 exit(0)。
  await confirmElevation(platformCaps, prefs);
  // 单实例仲裁：非首实例走深链转发或第二实例提示页，不再继续。
  if (!await claimSingleInstance(platformCaps, args, prefs)) return;
  // 窗口装饰、最小尺寸与上次几何（仅首实例路径）。
  applyStartupWindow(platformCaps, prefs);
  // SQLite 预加载 / 版本号与显示后端日志 / 全局 UA。
  await prepareNativeRuntime();
  // 会话存储与凭据预取（vault 不可用只降级）。
  final sessionStore = await initializeVaultAndSecrets(prefs);
  // 注入宿主运行时与图片缓存上限。
  installApisRuntime(sessionStore: sessionStore, prefs: prefs);
  // 协议注册 / runApp / 首帧日志 / 深链订阅。
  mountApplication(platformCaps, prefs);
}
