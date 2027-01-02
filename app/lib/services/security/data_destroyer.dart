// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 敏感数据安全销毁（对齐「不可逆覆盖写入并删除」语义）。
///
/// 提供本机含账号凭据的敏感文件清单与不可逆擦除：
/// - 流媒体服务器凭据（`streaming_servers.json`，password/accessToken 已由
///   凭据保险库接管，文件仅存非敏感字段；此文件擦除用于清空服务器列表）
/// - 第三方账号会话（`netease_session.json`，NT cookies + KG token）
///
/// 擦除 = 随机数据多次覆盖写入（默认 3 遍）再删除，避免常规恢复手段
/// （数据恢复工具 / 文件系统残留）取回凭据。
///
/// 注意：仅处理文件层；「主动失效 token」（平台登出 API）与内存登录态
/// 清理由调用方（安全设置面板）编排，销毁流程见 settings/security_section.dart。
library;

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../../stores/data_dir.dart';
import '../../utils/safe_file.dart';

/// 覆盖写入遍数（越多越难恢复，3 遍已可对抗常规数据恢复工具）。
const int shredPasses = 3;

/// 单文件销毁结果。
class ShredResult {
  const ShredResult({
    required this.path,
    required this.existed,
    required this.shredded,
    this.bytes = 0,
  });

  final String path;
  final bool existed;

  /// 文件存在时是否完成覆盖 + 删除。
  final bool shredded;
  final int bytes;
}

/// 流媒体服务器凭据文件（password/accessToken 经凭据保险库加密存储，
/// 本文件仅含非敏感字段；擦除用于清空服务器列表，凭据随 vault 一并失效）。
String streamingServersPath() => '${resolveDataDir()}/streaming_servers.json';

/// 第三方账号会话文件（NT cookies + KG token，明文 JSON）。
/// 新版已由凭据保险库（vault）接管，此文件仅存历史明文用于迁移/兜底清理。
String sessionStorePath() => '${resolveDataDir()}/netease_session.json';

/// 凭据保险库文件（加密模式为 AES-256-GCM 密文；显式 plain 模式则为明文）。
/// 销毁会话须连 [VaultProcess.destroy] 一并清除 OS 份额 / device.key / .bak，
/// 仅删文件不足以失效。
///
/// SEC-10：MCP 访问密钥（uid `mcp:accessKey`）亦存于 vault，随本项销毁；
/// 旧版明文 `prefs.json` 键由 McpKeyStore.clearLegacy 移除（不整文件擦除，
/// 避免连其它偏好一并销毁）。
String vaultFilePath() => '${resolveDataDir()}/credentials.vault';

/// 覆盖写入并删除单个文件（不存在时返回 existed=false，不报错）。
///
/// 覆盖用 [Random.secure] 随机字节分块写入，每遍 [flushSync] 落盘；
/// 文件被占用等导致删除失败时静默（尽力而为，不抛异常）。
ShredResult shredFile(String path, {int passes = shredPasses}) {
  // 安全前置：只擦除**普通文件**（不跟随符号链接）——否则「顺链覆盖写」会把链接指向的
  // 任意文件抹掉；FIFO / 目录 / 设备同样不得进入覆盖流程。
  if (!SafeFile.isRegularFile(path, allowSymlink: false)) {
    final existed =
        FileSystemEntity.typeSync(path, followLinks: false) !=
        FileSystemEntityType.notFound;
    return ShredResult(path: path, existed: existed, shredded: false);
  }
  final f = File(path);
  final len = f.lengthSync();
  final rng = Random.secure();
  var deleted = false;
  try {
    final raf = f.openSync(mode: FileMode.write);
    try {
      // 覆盖后保持原长度（不 truncate），再整体覆盖一次防残留
      final buf = Uint8List(1 << 16);
      for (var i = 0; i < passes; i++) {
        raf.setPositionSync(0);
        var remaining = len;
        while (remaining > 0) {
          final n = remaining < buf.length ? remaining : buf.length;
          for (var j = 0; j < n; j++) {
            buf[j] = rng.nextInt(256);
          }
          raf.writeFromSync(buf, 0, n);
          remaining -= n;
        }
        raf.flushSync();
      }
    } finally {
      raf.closeSync();
    }
    try {
      f.deleteSync();
      deleted = true;
    } catch (_) {
      deleted = false;
    }
  } catch (_) {
    // 打开/写入失败：放弃覆盖（文件保持原样，调用方可感知 shredded=false）
  }
  return ShredResult(path: path, existed: true, shredded: deleted, bytes: len);
}

/// 统一销毁入口：逐项覆盖删除。
///
/// 返回逐文件结果（与请求顺序一致）；`existed && !shredded` 表示彻底失败
/// （文件被占用、非普通文件等，需人工处理）。
List<ShredResult> destroySensitiveFiles(
  List<String> paths, {
  int passes = shredPasses,
}) {
  return [for (final p in paths) shredFile(p, passes: passes)];
}
