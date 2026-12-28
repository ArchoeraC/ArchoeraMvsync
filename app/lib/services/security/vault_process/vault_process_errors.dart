// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../vault_process.dart';

/// m2a 初始化结果：会话锚点（已保存于 `vault.auth`）+ 仅此一次展示的恢复码。
typedef VaultInitM2a = ({String anchor, String recoveryCode});

/// vault 版本异常原因（结构化枚举，UI 按此映射 l10n 文案）：
///   - [binaryReplaced]：`--version` 生产标记校验失败（默认路径二进制被替换/
///     非官方构建/损坏），副本已删除、解密被拒；
///   - [markerMissing]：握手应答缺少构建标记（版本协议不符/旧版二进制）；
///   - [markerMismatch]：握手应答构建标记非官方生产（PROD）标记。
enum VaultFatalReason { binaryReplaced, markerMissing, markerMismatch }

/// vault 操作失败的结构化原因（UI 按此映射 l10n 文案，避免把
/// [VaultException.message] 里的中文技术信息直接 toast 上屏）：
///   - [notFound]：二进制未找到（bundle/native 或 dev 产物路径）；
///   - [unavailable]：启动校验未通过 / 二进制未校验；
///   - [processStartTimeout]：进程启动超时；
///   - [processStartFailed]：进程启动失败（ProcessException）；
///   - [processCommTimeout]：进程无响应超时；
///   - [processCommFailed]：进程通信失败（收尾阶段非预期异常）；
///   - [handshakeFailed]：握手应答校验失败 / 握手超时 / 握手异常；
///   - [passwordRequired]：m1 解锁未提供口令；
///   - [passwordOrRecoveryRequired]：m2a 解锁未提供口令或恢复码；
///   - [anchorInvalid]：锚点文件异常（非普通文件 / 读取失败）；
///   - [anchorMismatch]：锚点不一致（凭据库可能已被替换）；
///   - [processExited]：vault 进程异常退出（非 err 应答）；
///   - [selfVerifyFailed]：新库自验证失败（口令与写入因子不一致）；
///   - [initResponseInvalid]：m2a 初始化响应缺少锚点或恢复码；
///   - [unknown]：其他未分类失败（UI 用通用文案兜底）。
enum VaultErrorReason {
  notFound,
  unavailable,
  processStartTimeout,
  processStartFailed,
  processCommTimeout,
  processCommFailed,
  handshakeFailed,
  passwordRequired,
  passwordOrRecoveryRequired,
  anchorInvalid,
  anchorMismatch,
  processExited,
  selfVerifyFailed,
  initResponseInvalid,
  unknown,
}

/// vault 操作失败（进程退出非零 / `err` 响应 / 二进制缺失 / 握手/锚点校验失败）。
class VaultException implements Exception {
  const VaultException(this.message, {this.reason});

  /// 原始技术信息（含 vault 进程 err 文本 / 路径等）：只用于日志，不上屏。
  final String message;

  /// 面向用户的结构化原因（UI 按此映射 l10n 文案）；null = 非预期失败，
  /// UI 用通用文案兜底（如 `vaultErrGeneric`）。
  final VaultErrorReason? reason;

  @override
  String toString() => 'VaultException: $message';
}

/// 设备变更/熵文件损坏且 vault 有口令封装：需「恢复口令」解锁（serve `err NEED_RECOVERY`）。
/// 与普通解锁失败的区别：不计入锁定退避、UI 应弹恢复流而非报错。
class VaultNeedRecoveryException extends VaultException {
  const VaultNeedRecoveryException(super.message);

  @override
  String toString() => 'VaultNeedRecoveryException: $message';
}

/// 份额不配对（serve `err SHARE_MISMATCH`，GCM 认证失败）：vault 文件与授权侧
/// 份额 S 不配对——口令错误 / 份额被替换 / 文件被篡改。已触发锁定退避，
/// UI 应提示「凭据保险库不配对，需销毁重建」。
class VaultShareMismatchException extends VaultException {
  const VaultShareMismatchException(super.message);

  @override
  String toString() => 'VaultShareMismatchException: $message';
}

/// 授权侧份额缺失（serve `err SHARE_MISSING`）：vault 文件存在但对应后端
/// 无 S 份额，数据不可恢复——UI 应引导销毁重建。
class VaultShareMissingException extends VaultException {
  const VaultShareMissingException(super.message);

  @override
  String toString() => 'VaultShareMissingException: $message';
}

/// 份额后端不配对（serve `err SHARE_BACKEND_MISMATCH`，v4 指纹校验）：vault
/// 文件头记录的 backend ≠ 当前实际存储后端——不同构建形态（PROD=OS 安全存储 /
/// TEST=明文文件）混用同一数据目录所致，S 份额与凭据库永久不配对。
/// 非爆破向量（不触发锁定退避）；UI 应明确引导「销毁重建」而非反复重试。
class VaultShareBackendMismatchException extends VaultException {
  const VaultShareBackendMismatchException(super.message);

  @override
  String toString() => 'VaultShareBackendMismatchException: $message';
}

/// vault 版本/构建标记异常（握手应答 marker 非 PROD 或缺失，仅默认路径
/// 二进制触发）：副本已删除、解密已拒绝、[VaultProcess.versionFatal] 已置位——
/// UI 显示「仅允许用户退出」页（fail-closed，不降级）。
class VaultVersionException extends VaultException {
  const VaultVersionException(super.message);

  @override
  String toString() => 'VaultVersionException: $message';
}
