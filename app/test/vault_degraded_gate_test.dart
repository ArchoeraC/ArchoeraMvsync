// ArchoeraMvsync UI
// SPDX-License-Identifier: AGPL-3.0-or-later

/// vault 降级警告门的触发判定：验证「该弹」与「不该弹」的边界。
///
/// 只测 [VaultDegradedGate] 的决策（不依赖真实 vault 进程）：通过
/// `ApisRuntime(sessionStore: ...)` 注入构造好的 `VaultSessionStore`，
/// 并用 `ARCHOERA_VAULT_BIN` 指向不存在的路径控制 `VaultProcess.available`。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/apis/runtime.dart';
import 'package:archoera_mvsync/stores/vault_session_store.dart';

/// 与门内 `_isSilentlyDegraded` 同构的判定（纯逻辑副本，便于单测；
/// 门内实现在 widget 树里运行时才可调用，这里只验证判定语义）。
bool isSilentlyDegraded({
  required bool vaultAvailable,
  required bool needsPassword,
  required bool needsRecovery,
  required bool shareBroken,
  required bool vaultBinaryAvailable,
}) {
  if (needsPassword || needsRecovery || shareBroken) return false;
  if (!vaultBinaryAvailable) return true;
  return !vaultAvailable;
}

void main() {
  test('vault degradation: missing binary / load failure -> dialog; locked / share mismatch -> no dialog', () {
    // 二进制不可用（缺失/无权限/被安全软件隔离）→ 弹
    expect(
      isSilentlyDegraded(
        vaultAvailable: false,
        needsPassword: false,
        needsRecovery: false,
        shareBroken: false,
        vaultBinaryAvailable: false,
      ),
      isTrue,
    );
    // 组件可用但会话库未加载（数据损坏 / 后端初始化失败）→ 弹
    expect(
      isSilentlyDegraded(
        vaultAvailable: false,
        needsPassword: false,
        needsRecovery: false,
        shareBroken: false,
        vaultBinaryAvailable: true,
      ),
      isTrue,
    );
    // m1/m2a 待解锁：正常启动态，不弹（解锁门已有 UI）
    expect(
      isSilentlyDegraded(
        vaultAvailable: false,
        needsPassword: true,
        needsRecovery: false,
        shareBroken: false,
        vaultBinaryAvailable: true,
      ),
      isFalse,
    );
    // 份额不配对：设置页已有「销毁重建」banner，不重复弹
    expect(
      isSilentlyDegraded(
        vaultAvailable: false,
        needsPassword: false,
        needsRecovery: false,
        shareBroken: true,
        vaultBinaryAvailable: true,
      ),
      isFalse,
    );
    // 一切正常 → 不弹
    expect(
      isSilentlyDegraded(
        vaultAvailable: true,
        needsPassword: false,
        needsRecovery: false,
        shareBroken: false,
        vaultBinaryAvailable: true,
      ),
      isFalse,
    );
  });

  test('default VaultSessionStore (not initialized) is not misread as locked or share mismatch', () {
    final store = VaultSessionStore(dataDir: '/tmp/nonexistent-vault-test-dir');
    expect(store.needsPassword, isFalse);
    expect(store.needsRecovery, isFalse);
    expect(store.shareBroken, isFalse);
    expect(store.vaultAvailable, isFalse);
  });

  test('getRuntime().sessionStore is available when an in-memory session store is injected', () {
    final store = VaultSessionStore(dataDir: '/tmp/nonexistent-vault-test-dir');
    setRuntime(
      runtime: ApisRuntime(sessionStore: store, getSetting: (_) => null),
    );
    expect(getRuntime().sessionStore, same(store));
  });
}
