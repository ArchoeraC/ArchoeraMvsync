// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../source_platform.dart';

/// 未注册源：保持旧行为（无法解析播放 URL、标签为 source 本身、不参与搜索）。
class _UnknownSourcePlatform extends SourcePlatform {
  _UnknownSourcePlatform(this.source);

  @override
  final String source;

  @override
  bool get searchable => false;

  @override
  bool get inAggregate => false;

  @override
  Future<String?> resolvePlayUrl(
    dynamic ref,
    Track track, {
    required String quality,
    String? streamingQuality,
    void Function(String message)? log,
  }) async {
    log?.call('暂不支持的播放源: ${track.source}（${track.title}）');
    return null;
  }
}
