// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// 媒体会话 / 曲目元数据 / 电源抑制 / 屏幕状态（`apl_media_*`、`apl_power_*`）。
part of '../platform_bindings.dart';

// ── 结构体 / 事件 / 函数签名 ──

final class AplTrackMetaFfi extends Struct {
  external AplStringFfi title;

  external AplStringFfi artist;

  external AplStringFfi album;

  @Int64()
  external int durationMs;

  external AplStringFfi artUrl;

  /// 本地封面字节（Windows 走内存流；其它平台忽略）。见 `setTrack`。
  external AplStringFfi artBytes;
}

final class AplSeekPayload extends Struct {
  @Int64()
  external int relMs;

  @Int64()
  external int absMs;
}

typedef _AplPowerInhibitC = Int32 Function(Int32 on);
typedef _AplPowerScreenC = Int32 Function(Int32 on);
typedef _AplMediaTrackC = Int32 Function(Pointer<AplTrackMetaFfi> track);
typedef _AplMediaPlaybackC = Int32 Function(
  Int32 state,
  Int64 positionMs,
  Double speed,
  Double volume,
  Int32 loop,
  Int32 shuffle,
);
typedef _AplMediaWindowC = Int32 Function(Int64 window);
typedef _AplPowerInhibitD = int Function(int on);
typedef _AplPowerScreenD = int Function(int on);
typedef _AplMediaTrackD = int Function(Pointer<AplTrackMetaFfi> track);
typedef _AplMediaPlaybackD = int Function(
  int state,
  int positionMs,
  double speed,
  double volume,
  int loop,
  int shuffle,
);
typedef _AplMediaWindowD = int Function(int window);

final class AplCommandEvent extends AplNativeEvent {
  const AplCommandEvent(this.command);
  final MediaCommand command;
}

final class AplSeekEvent extends AplNativeEvent {
  const AplSeekEvent({required this.relMs, required this.absMs});
  final int relMs;
  final int absMs;
}

final class AplScreenEvent extends AplNativeEvent {
  const AplScreenEvent(this.active);
  final bool active;
}

// ── 原生命令枚举翻译 ──

MediaCommand _commandFromNative(int raw) => switch (raw) {
  0 => MediaCommand.play,
  1 => MediaCommand.pause,
  2 => MediaCommand.toggle,
  3 => MediaCommand.stop,
  4 => MediaCommand.next,
  _ => MediaCommand.previous,
};

// ── 正向调用 ──

extension AplMediaCalls on PlatformBindings {
  int setSleepInhibit(bool on) => _powerInhibit(on ? 1 : 0);

  int setScreenEvents(bool on) => _powerScreen(on ? 1 : 0);

  int setPlayback(
    int state,
    int positionMs,
    double speed,
    double volume,
    int loop,
    int shuffle,
  ) => _mediaPlayback(state, positionMs, speed, volume, loop, shuffle);

  int setWindow(int window) => _mediaWindow(window);

  /// 拷贝曲目元数据到原生内存发起调用；调用同步返回后立即释放。
  int setTrack(
    String? title,
    String? artist,
    String? album,
    int? durationMs,
    String? artUrl,
  ) {
    if (title == null) return _mediaTrack(nullptr);
    final meta = calloc<AplTrackMetaFfi>();
    final pointers = <Pointer<Uint8>>[];
    try {
      _fillString(meta.ref.title, title, pointers);
      _fillString(meta.ref.artist, artist, pointers);
      _fillString(meta.ref.album, album, pointers);
      meta.ref.durationMs = durationMs ?? -1;
      _fillString(meta.ref.artUrl, artUrl, pointers);
      _fillArtBytes(meta.ref.artBytes, artUrl, pointers);
      return _mediaTrack(meta);
    } finally {
      for (final p in pointers) {
        malloc.free(p);
      }
      calloc.free(meta);
    }
  }
}
