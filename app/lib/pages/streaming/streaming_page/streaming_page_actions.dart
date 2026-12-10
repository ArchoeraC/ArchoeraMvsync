// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../streaming_page.dart';

extension _StreamingPageActions on _StreamingPageState {
  /// Tab 索引 → 流媒体状态层 tab key（与 TabBar / IndexedStack 顺序一致）。
  static const List<String> _tabKeys = [
    'songs',
    'albums',
    'artists',
    'playlists',
  ];

  String get _currentTabKey => _tabKeys[_tab.index];

  void _onTabChanged() {
    // 记住 Tab（跨壳内容卸载/重挂载恢复）。
    ref.read(streamingTabIndexProvider.notifier).set(_tab.index);
    if (_tab.indexIsChanging) return;
    _fetchCurrent();
  }

  void _fetchCurrent() {
    final n = ref.read(streamingProvider.notifier);
    switch (_currentTabKey) {
      case 'albums':
        n.fetchAlbums();
      case 'artists':
        n.fetchArtists();
      case 'playlists':
        n.fetchPlaylists();
      default:
        n.fetchSongs();
    }
  }

  void _refreshCurrent() =>
      ref.read(streamingProvider.notifier).refresh(tab: _currentTabKey);

  void _openStreamingSettings() {
    showSettingsDialog(context, category: SettingsCategory.mediaSource);
  }

  void _connectStreaming() {
    ref.read(streamingProvider.notifier).connect();
  }
}
