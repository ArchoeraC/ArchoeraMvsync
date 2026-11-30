// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// 托盘 / 上下文菜单 / 系统提示（`apl_tray_*`、`apl_notify`）。
part of '../platform_bindings.dart';

// ── 菜单项描述 / 结构体 / 事件 / 函数签名 ──

/// 托盘菜单项（对齐 `AplTrayMenuItem`）：id==0 为分隔符；checked==-1 非复选。
class AplTrayMenuItem {
  const AplTrayMenuItem({
    required this.id,
    this.label,
    this.enabled = true,
    this.checked = -1,
  });

  final int id;
  final String? label;
  final bool enabled;
  final int checked;
}

final class AplTrayCommandPayload extends Struct {
  @Int32()
  external int id;
}

/// 托盘菜单项镜像（对齐 `AplTrayMenuItem`）。
final class AplTrayMenuItemFfi extends Struct {
  @Int32()
  external int id;

  @Int32()
  external int enabled;

  @Int32()
  external int checked;

  external AplStringFfi label;
}

typedef _AplNotifyC = Int32 Function(Pointer<Utf8> title, Pointer<Utf8> body);
typedef _AplTrayCreateC = Int32 Function(Pointer<Utf8> iconPath);
typedef _AplTrayDestroyC = Int32 Function();
typedef _AplTraySetIconC = Int32 Function(Pointer<Utf8> iconPath);
typedef _AplTraySetTooltipC = Int32 Function(Pointer<Utf8> tooltip);
typedef _AplTraySetVisibleC = Int32 Function(Int32 visible);
typedef _AplTraySetMenuC = Int32 Function(
  Pointer<AplTrayMenuItemFfi> items,
  Int32 count,
);
typedef _AplTraySetMenuTriggerC = Int32 Function(Int32 trigger);
typedef _AplNotifyD = int Function(Pointer<Utf8> title, Pointer<Utf8> body);
typedef _AplTrayCreateD = int Function(Pointer<Utf8> iconPath);
typedef _AplTrayDestroyD = int Function();
typedef _AplTraySetIconD = int Function(Pointer<Utf8> iconPath);
typedef _AplTraySetTooltipD = int Function(Pointer<Utf8> tooltip);
typedef _AplTraySetVisibleD = int Function(int visible);
typedef _AplTraySetMenuD = int Function(
  Pointer<AplTrayMenuItemFfi> items,
  int count,
);
typedef _AplTraySetMenuTriggerD = int Function(int trigger);

/// 托盘左键单击。
final class AplTrayClickEvent extends AplNativeEvent {
  const AplTrayClickEvent();
}

/// 托盘左键双击。
final class AplTrayDoubleClickEvent extends AplNativeEvent {
  const AplTrayDoubleClickEvent();
}

/// 托盘右键。
final class AplTrayRightClickEvent extends AplNativeEvent {
  const AplTrayRightClickEvent();
}

/// 托盘菜单项点击（id 为菜单项 id）。
final class AplTrayMenuCommandEvent extends AplNativeEvent {
  const AplTrayMenuCommandEvent(this.id);
  final int id;
}

// ── 正向调用 ──

extension AplTrayCalls on PlatformBindings {
  /// 系统提示（UTF-8）。用于“已有实例”等无 UI 框架场景。
  int notify(String title, String body) {
    final t = title.toNativeUtf8();
    final b = body.toNativeUtf8();
    try {
      return _notify(t, b);
    } finally {
      malloc.free(t);
      malloc.free(b);
    }
  }

  // ── 托盘正向调用 ──

  /// 创建托盘（[iconPath] 绝对路径；Windows .ico，其余 .png）。返回 0=成功。
  int trayCreate(String iconPath) {
    final p = iconPath.toNativeUtf8();
    try {
      return _trayCreateFn(p);
    } finally {
      malloc.free(p);
    }
  }

  int trayDestroy() => _trayDestroyFn();

  int traySetIcon(String iconPath) {
    final p = iconPath.toNativeUtf8();
    try {
      return _traySetIconFn(p);
    } finally {
      malloc.free(p);
    }
  }

  int traySetTooltip(String tooltip) {
    final p = tooltip.toNativeUtf8();
    try {
      return _traySetTooltipFn(p);
    } finally {
      malloc.free(p);
    }
  }

  int traySetVisible(bool visible) => _traySetVisibleFn(visible ? 1 : 0);

  /// 菜单唤出方式：true=左键点击（Linux SNI），false=右键。
  int traySetMenuTrigger(bool leftClick) =>
      _traySetMenuTriggerFn(leftClick ? 0 : 1);

  /// 设置扁平上下文菜单；空列表清除。label 拷贝到原生内存，调用后释放。
  int traySetMenu(List<AplTrayMenuItem> items) {
    if (items.isEmpty) return _traySetMenuFn(nullptr, 0);
    final arr = calloc<AplTrayMenuItemFfi>(items.length);
    final pointers = <Pointer<Uint8>>[];
    try {
      for (var i = 0; i < items.length; i++) {
        final it = items[i];
        arr[i].id = it.id;
        arr[i].enabled = it.enabled ? 1 : 0;
        arr[i].checked = it.checked;
        _fillString(arr[i].label, it.label, pointers);
      }
      return _traySetMenuFn(arr, items.length);
    } finally {
      for (final p in pointers) {
        malloc.free(p);
      }
      calloc.free(arr);
    }
  }
}
