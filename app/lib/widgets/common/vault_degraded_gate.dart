// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:material_ui/material_ui.dart';

import '../../apis/runtime.dart';
import '../../app/router.dart' show rootNavigatorKey;
import '../../l10n/l10n.dart';
import '../../services/log/log.dart';
import '../../services/security/vault_process.dart';
import '../../stores/vault_session_store.dart';
import '../dialogs/s_dialog.dart';

import 'package:archoera_mvsync/eta/icon/eta_icons.dart';

/// 凭据保险库降级警告门：vault 组件整体不可用（二进制丢失/权限不足/
/// 被安全软件误伤/数据损坏）时，应用仍能启动，但登录态**只保鲜本次会话**
/// （重启即丢）——此前该降级只写日志，用户遇到时会误以为「登录莫名其妙失效」。
///
/// 本门在首帧后弹一次显式警告（每个进程一次，用户点「知道了」关闭即可），
/// 说明降级事实、影响与恢复办法（重新安装/修复文件权限）。
///
/// **不弹**的两种情况（避免打扰）：
/// - m1/m2a 口令模式本会话待解锁（[VaultSessionStore.needsPassword]）：
///   登录态将在解锁后恢复，属正常启动态（解锁门已有 UI）；
/// - 份额不配对（[VaultSessionStore.shareBroken]）：设置页已有「销毁重建」banner；
/// - 版本 fatal（[VaultProcess.versionFatal]）：版本门已全屏拦截；
/// - 开发态 / 测试（运行时尚未注入）：判定保守返回 false。
///
/// 判定用 [VaultProcess.available]（路径可解析 + 未触发版本 fatal）与
/// [VaultSessionStore.vaultAvailable]（加载成功）而非异常文本——不靠字符串猜测。
class VaultDegradedGate extends StatefulWidget {
  const VaultDegradedGate({super.key, required this.child});

  final Widget child;

  /// vault 是否处于「静默降级」：组件不可用或会话库未就绪，且不属于
  /// 待解锁 / 份额不配对 / 版本 fatal 这些已有独立 UI 的状态。
  /// 纯判定（不弹窗），供 widget 测试与调用方直接复用。
  static bool isSilentlyDegraded() {
    try {
      final s = getRuntime().sessionStore;
      final store = s is VaultSessionStore ? s : null;
      // 已有独立 UI 的状态：不重复弹（解锁门 / 设置页 banner / 版本 fatal 页）
      if (store != null &&
          (store.needsPassword ||
              store.needsRecovery ||
              store.shareBroken)) {
        return false;
      }
      if (VaultProcess.versionFatal.value != null) return false;
      // vault 二进制不可用：缺文件 / 无权限 / 被安全软件隔离 / 版本异常已删
      if (!VaultProcess.available) return true;
      // 组件可用但会话库加载失败（数据损坏 / 后端初始化失败）：登录态仅内存
      return store != null && !store.vaultAvailable;
    } catch (_) {
      // 运行时尚未注入（widget 测试 / 启动早期）：不弹
      return false;
    }
  }

  @override
  State<VaultDegradedGate> createState() => _VaultDegradedGateState();
}

class _VaultDegradedGateState extends State<VaultDegradedGate> {
  bool _shown = false;

  @override
  void initState() {
    super.initState();
    // 首帧后再弹（MaterialApp/Localizations/Navigator 就绪），并且**再等一个
    // 微任务轮次**：启动期会话加载在首帧后异步进行，若过早判定
    // `!store.vaultAvailable` 会把「尚未加载完」误判为降级。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Future<void>.microtask(_maybeWarn);
    });
  }

  Future<void> _maybeWarn() async {
    if (_shown || !mounted) return;
    _shown = true;
    if (!VaultDegradedGate.isSilentlyDegraded()) return;
    Log.w('vault', 'vault unavailable, login state lasts only this session (degraded warning already shown to user)');
    if (!mounted) return;
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    // 用根 navigator 挂 dialog（本门位于 MaterialApp.builder，在 Navigator 之上；
    // 与 VaultCrashGate 不同——后者挂在 Navigator 之下，可直接用 showDialog）。
    // `SDialog.show` 内部是 `showDialog(useRootNavigator: false)`，传根 nav 的
    // context 即可定位到根 Navigator 的 overlay。
    final navCtx = rootNavigatorKey.currentContext;
    if (navCtx == null) return;
    await SDialog.show<void>(
      navCtx,
      title: l10n.vaultDegradedTitle,
      width: 460,
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(navCtx).pop(),
          child: Text(l10n.vaultCrashDismiss),
        ),
      ],
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(EtaIcons.warningOutline, size: 20, color: scheme.error),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              l10n.vaultDegradedDesc,
              style: const TextStyle(fontSize: 13, height: 1.5),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
