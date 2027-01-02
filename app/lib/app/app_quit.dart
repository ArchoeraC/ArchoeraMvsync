// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 统一退出入口（绕开 Flutter Linux GTK teardown 崩溃）。
library;

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../apis/runtime.dart';
import '../services/playback/era_warm_keeper.dart';
import '../services/playback/playback_notifier.dart';
import '../services/log/log.dart';
import '../services/platform/platform_capabilities.dart';
import '../services/platform/window_geometry.dart';
import '../stores/vault_session_store.dart';

/// 退出应用（所有退出路径统一走此入口）。
///
/// 背景：Flutter Linux GTK embedder 已知缺陷——`windowManager.destroy()`
/// （底层 gtk_window_close）触发 FlView teardown 竞态：
/// `FlutterEngineRemoveView returned kInvalidArguments（implicit view
/// cannot be removed）` 后 GTK 继续访问已释放 widget（use-after-free），
/// 退出必现 SIGSEGV（TriOS / MusicPod / yubioath-flutter / gleec-wallet
/// 同病，2026-08 尚无稳定修复）。规避：**不走 GTK 关闭链**，落盘关键
/// 状态后直接 `exit(0)`——进程退出由 OS 回收，天然绕开 GTK 销毁竞态。
///
/// 退出前保证：
/// - 播放现场同步落盘（原由 [PlaybackNotifier] dispose 承担，exit 不触发）；
/// - vault 会话写队列 flush（save/clear 为异步 enqueue，exit 会丢 pending）；
/// - 短暂等待引擎 FFI / 后台 isolate 收尾（引擎线程随进程退出回收）。
///
/// [reason] 仅用于日志区分退出来源（用户请求 / 系统关机注销）。
///
/// [beforeExit] 在所有落盘 / 桥接收尾完成之后、`exit(0)` 之前调用，用于退出前
/// 的最后停顿（例如系统关机时的「即将退出」倒计时提示）。钩子抛错只记日志，
/// 绝不会把进程留在退出流程里；钩子内的等待不影响保存（保存已在它之前完成）。
Future<void> quitApplication(
  WidgetRef ref, {
  String reason = 'user request',
  Future<void> Function()? beforeExit,
}) => quitApplicationWith(
  ProviderScope.containerOf(ref.context),
  reason: reason,
  beforeExit: beforeExit,
);

/// 与 [quitApplication] 相同，但以 [ProviderContainer] 为输入。
///
/// 供**没有 WidgetRef** 的调用点使用（如自绘标题栏的关闭按钮）；两者共用同一条
/// 落盘 / 平台桥接收尾 / `exit(0)` 路径，避免多套退出逻辑。
Future<void> quitApplicationWith(
  ProviderContainer container, {
  String reason = 'user request',
  Future<void> Function()? beforeExit,
}) async {
  Log.i('lifecycle', 'normal quit ($reason)');
  // 播放现场同步落盘（会话记忆关闭时 _persistSession 内部自行跳过）
  container.read(playbackProvider.notifier).persistNow();
  // vault 会话写队列 flush（登录态/凭据不丢；仅 vault 实现有异步队列）
  final store = getRuntime().sessionStore;
  if (store is VaultSessionStore) {
    await store.flush();
  }
  // 窗口几何（ABI v11 `get_size` / `get_position`）：最大化 / 全屏退出不写，
  // 保留上次普通窗口的尺寸与位置；桥接不可用 / 查询失败忽略。
  saveWindowGeometry(container);
  // 平台桥接收尾：停 inhibit 线程 / 关单实例互斥体 / SMTC(WinRT) deinit。
  // 必须在 exit(0) 前（此时 COM 仍初始化），否则 WinRT 对象会在进程退出时
  // 晚于 COM uninit 释放 → 崩溃；同时避免内存泄漏。
  await container.read(platformCapabilitiesProvider).dispose();
  // M7：撤销未触发的温存回收单次定时器（不在这里同步调用 C 回收/释放库引用：
  // 退出路径不得阻塞，也不能在池线程仍运行时 dlclose；进程退出由 OS 回收）。
  EraWarmKeeper.instance.onAppExit();
  // 退出前的最后停留（如系统关机时的「即将退出」倒计时）：落盘与桥接收尾都已在
  // 此之前完成，所以这里等待多久都不会影响数据完整性。
  if (beforeExit != null) {
    try {
      await beforeExit();
    } catch (e) {
      Log.w('lifecycle', 'pre-exit hook failed: $e');
    }
  }
  // 给引擎 FFI / 后台 isolate 短暂收尾后退出
  await Future<void>.delayed(const Duration(milliseconds: 200));
  exit(0);
}
