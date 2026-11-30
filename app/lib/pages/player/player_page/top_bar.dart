// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../player_page.dart';

class _PlayerTopBar extends StatelessWidget {
  const _PlayerTopBar({
    required this.l10n,
    required this.showLyrics,
    required this.hasLyrics,
    required this.colorScheme,
    required this.current,
    required this.quality,
    required this.qualityLevels,
    required this.isFullScreen,
    required this.layoutId,
    required this.onClose,
    required this.onSelectLayout,
    required this.onToggleLyrics,
    required this.onSelectQuality,
    required this.onToggleFullscreen,
    required this.borderless,
  });

  final AppLocalizations l10n;
  final bool showLyrics;
  final bool hasLyrics;
  final ColorScheme colorScheme;
  final Track? current;
  final String quality;
  final List<String> qualityLevels;
  final bool isFullScreen;

  /// 当前布局 id（顶栏布局切换菜单的选中态）。
  final String layoutId;

  final VoidCallback onClose;
  final ValueChanged<String> onSelectLayout;
  final VoidCallback? onToggleLyrics;
  final ValueChanged<String> onSelectQuality;
  final Future<void> Function() onToggleFullscreen;

  /// 无边框窗口：顶栏空白处整行可拖动窗口（窗口按钮不放播放页）。
  final bool borderless;

  @override
  Widget build(BuildContext context) {
    final row = Row(
      children: [
        IconButton(
          tooltip: l10n.playerBarCollapsePlayer,
          onPressed: onClose,
          icon: const Icon(EtaIcons.downSmall),
          iconSize: 32,
        ),
        const SizedBox(width: 4),
        Tooltip(
          message: showLyrics
              ? l10n.playerBarHideLyrics
              : l10n.playerBarShowLyrics,
          child: InkResponse(
            radius: 24,
            onTap: onToggleLyrics,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Icon(
                EtaIcons.fileMusicOutline,
                size: 26,
                color:
                    (showLyrics
                            ? colorScheme.primary
                            : colorScheme.onSurfaceVariant)
                        .withValues(
                          alpha: onToggleLyrics == null
                              ? 0.35
                              : (hasLyrics ? 1 : 0.35),
                        ),
              ),
            ),
          ),
        ),
        const Spacer(),
        const _SleepTimerButton(),
        // 均衡器快捷面板（与设置页共用同一份偏好，改动即时生效）。
        const EqualizerQuickButton(),
        // 当前曲目可切音质档位。
        if (current != null)
          QualityMenu(
            levels: qualityLevels,
            current: quality,
            onSelected: onSelectQuality,
          ),
        // 播放页内快速切换布局（与设置里的「封面布局」同一份偏好）。
        _LayoutMenuButton(
          l10n: l10n,
          currentId: layoutId,
          onSelected: onSelectLayout,
        ),
        Tooltip(
          message: isFullScreen
              ? l10n.playerBarExitFullscreen
              : l10n.playerBarFullscreen,
          child: IconButton(
            onPressed: onToggleFullscreen,
            icon: Icon(
              isFullScreen ? EtaIcons.fullscreenExit : EtaIcons.fullscreen,
            ),
          ),
        ),
      ],
    );
    return SizedBox(
      height: 56,
      child: borderless ? WindowDragArea(child: row) : row,
    );
  }
}

/// 播放页布局切换（顶栏）：列出注册表内的布局，选中即写偏好；
/// 页面布局层由 `PlayerLayoutSwitcher` 做左出右进的滑动过渡。
class _LayoutMenuButton extends StatelessWidget {
  const _LayoutMenuButton({
    required this.l10n,
    required this.currentId,
    required this.onSelected,
  });

  final AppLocalizations l10n;
  final String currentId;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopupMenuButton<String>(
      tooltip: l10n.settingsCoverLayout,
      icon: const Icon(EtaIcons.columnsOutline),
      constraints: const BoxConstraints(minWidth: 236, maxWidth: 320),
      onSelected: onSelected,
      itemBuilder: (context) => [
        for (final layout in playerLayouts)
          CheckedPopupMenuItem<String>(
            value: layout.id,
            checked: layout.id == currentId,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _LayoutPreview(id: layout.id, scheme: scheme),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    playerLayoutLabel(l10n, layout.id),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// 睡眠定时按钮（播放页顶栏）：预设倒计时 / 自定义 / 播完当前曲 /
/// 到时播完再暂停 / 关闭。
class _SleepTimerButton extends ConsumerWidget {
  const _SleepTimerButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final timer = ref.watch(sleepTimerProvider);
    final prefs = ref.watch(appPrefsProvider);
    final finishTrack = prefs.sleepFinishTrack;
    final remaining = timer.mode == SleepMode.duration
        ? formatClock(timer.remaining)
        : '';
    final tooltip = timer.mode == SleepMode.endOfTrack
        ? l10n.sleepTimerEndOfTrack
        : timer.active
        ? '${l10n.sleepTimer} · $remaining'
        : l10n.sleepTimer;
    return PopupMenuButton<String>(
      tooltip: tooltip,
      icon: Icon(
        EtaIcons.stopwatchOutline,
        color: timer.active ? Theme.of(context).colorScheme.primary : null,
      ),
      onSelected: (v) async {
        final n = ref.read(sleepTimerProvider.notifier);
        if (v == 'finishTrack') {
          ref.read(appPrefsProvider.notifier).setSleepFinishTrack(!finishTrack);
          return;
        }
        if (v == 'off') {
          n.cancel();
          return;
        }
        if (v == 'eot') {
          n.startEndOfTrack();
          return;
        }
        if (v == 'custom') {
          final initial = prefs.sleepTimerCustomMinutes ?? 30;
          final m = await showSleepTimerMinutesDialog(
            context,
            initialMinutes: initial,
          );
          if (m == null) return;
          ref.read(appPrefsProvider.notifier).setSleepTimerCustomMinutes(m);
          n.startDuration(Duration(minutes: m));
          return;
        }
        if (v.startsWith('min:')) {
          final m = int.tryParse(v.substring(4));
          if (m != null) n.startDuration(Duration(minutes: m));
        }
      },
      itemBuilder: (context) => [
        CheckedPopupMenuItem<String>(
          value: 'finishTrack',
          checked: finishTrack,
          child: Text(l10n.sleepTimerFinishTrack),
        ),
        const PopupMenuDivider(),
        for (final m in prefs.sleepTimerPresets)
          PopupMenuItem(
            value: 'min:$m',
            child: Text(l10n.sleepTimerMinutes(minutes: m)),
          ),
        PopupMenuItem(value: 'custom', child: Text(l10n.sleepTimerCustom)),
        const PopupMenuDivider(),
        PopupMenuItem(value: 'eot', child: Text(l10n.sleepTimerEndOfTrack)),
        PopupMenuItem(value: 'off', child: Text(l10n.sleepTimerOff)),
      ],
    );
  }
}
