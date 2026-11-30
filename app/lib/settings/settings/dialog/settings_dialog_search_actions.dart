// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../settings_dialog.dart';

/// 搜索结果跳转与滚动定位：切分类 → 滚到设置行 → 播放高亮脉冲。
extension _SettingsDialogSearchActions on _SettingsDialogState {
  /// 搜索命中：切到所属分类 → 滚到对应设置行 → 闪几下高亮。
  void _jumpToSearchEntry(_SearchEntry entry) {
    _setCategory(entry.category);
    _clearQuery();
    final label = entry.title;
    // 新分类内容要到下一帧才构建/布局，先等一帧再测量位置。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealSetting(label);
    });
  }

  /// 定位 [label] 对应的设置行；内容可能异步挂载（服务器列表等），少量帧重试。
  void _revealSetting(String label, {int attempt = 0}) {
    if (!mounted) return;
    final target = settingsAnchors.lookup(label);
    if (target == null) {
      if (attempt >= 8) return;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _revealSetting(label, attempt: attempt + 1),
      );
      return;
    }
    unawaited(_scrollToAndFlash(target));
  }

  Future<void> _scrollToAndFlash(BuildContext target) async {
    // 滚到视口上方 18% 处（留出上下文），再在落点闪高亮。
    await Scrollable.ensureVisible(
      target,
      alignment: 0.18,
      duration: animDuration(context, const Duration(milliseconds: 320)),
      curve: Curves.easeOutCubic,
    );
    if (!mounted || !target.mounted) return;
    _startFlash(target);
  }
}
