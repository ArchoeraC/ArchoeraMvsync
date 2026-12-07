// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Linux 显示后端偏好：「以 X11 启动」（下次启动生效）。
///
/// 后端必须在 GTK/GDK 初始化**之前**定好，那时 Dart 还没起来，所以这里不写
/// `prefs.json`，而是单独落一个纯文本标记文件 `<数据目录>/linux-backend`：
///
/// - 内容 `x11`：下次启动走 XWayland（`GDK_BACKEND=x11`）
/// - 文件缺失 / 其它内容：自动（原生 Wayland 会话用 Wayland，X11 会话用 X11）
///
/// 原生 runner 的实现见 `app/linux/runner/main.cc`（`x11_preference_enabled`），
/// 两侧路径推导必须保持一致：`ARCHOERA_DATA_DIR` 优先，
/// 否则 `$HOME/.local/share/ArchoeraMvsync`（与 [resolveDataDir] 相同）。
///
/// 语义边界：
/// - 只影响 GDK 后端选择，不改变窗口控制 / 托盘 / 输入法等既有能力；
/// - 命令行 `--x11` / `--wayland` 优先于本偏好；显式设置了 `GDK_BACKEND`
///   环境变量时本偏好不覆盖它；
/// - 会话里没有 `DISPLAY`（无 XWayland）时原生侧自动回退，不会把应用卡死。
library;

import 'dart:io' show File, Platform;

import '../../stores/data_dir.dart';
import '../../utils/safe_file.dart';

/// 偏好取值：走 XWayland。
const String linuxBackendX11 = 'x11';

/// 偏好取值：自动（不干预 GDK 后端选择）。
const String linuxBackendAuto = 'auto';

/// 标记文件路径（与原生 runner 的推导保持一致）。
///
/// [dataDir] 仅测试注入用；生产路径取 [resolveDataDir]。
String linuxBackendMarkerPath([String? dataDir]) =>
    '${dataDir ?? resolveDataDir()}/linux-backend';

/// 读取偏好；文件缺失 / 读取失败 / 内容未知一律按 [linuxBackendAuto]。
String linuxBackendPreference({String? dataDir}) {
  try {
    final text = SafeFile.readString(linuxBackendMarkerPath(dataDir));
    if (text == null) return linuxBackendAuto;
    return text.trim().toLowerCase() == linuxBackendX11
        ? linuxBackendX11
        : linuxBackendAuto;
  } catch (_) {
    return linuxBackendAuto;
  }
}

/// 写入偏好；[linuxBackendAuto] 删除标记文件。失败返回 false（调用方提示）。
bool setLinuxBackendPreference(String backend, {String? dataDir}) {
  final path = linuxBackendMarkerPath(dataDir);
  try {
    if (backend == linuxBackendX11) {
      return SafeFile.writeAtomicString(path, '$linuxBackendX11\n');
    }
    final file = File(path);
    if (file.existsSync()) file.deleteSync();
    return true;
  } catch (_) {
    return false;
  }
}

/// 当前进程实际使用的显示后端：`x11` / `wayland` / null（无法判定）。
///
/// 只用于设置页提示，判定依据是 GDK 同一组环境变量（runner 已把
/// `--x11` / 设置项翻译成 `GDK_BACKEND`），不额外探测、不新增 ABI。
String? linuxActiveBackend() {
  if (!Platform.isLinux) return null;
  final forced = Platform.environment['GDK_BACKEND'];
  if (forced != null && forced.isNotEmpty) {
    final first = forced.split(',').first.trim().toLowerCase();
    if (first == 'x11' || first == 'wayland') return first;
  }
  final wayland = Platform.environment['WAYLAND_DISPLAY'];
  if (wayland != null && wayland.isNotEmpty) return 'wayland';
  final display = Platform.environment['DISPLAY'];
  if (display != null && display.isNotEmpty) return 'x11';
  return null;
}