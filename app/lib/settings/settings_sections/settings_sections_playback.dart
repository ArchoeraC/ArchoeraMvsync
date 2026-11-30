// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../settings_sections.dart';

// ── 播放 ──────────────────────────────────────────────────────────────

/// 播放分类：直通 / 会话记忆 / 关闭行为 / 电源 / 频谱 / 切歌动效 / 快捷键。
class PlaybackSection extends ConsumerStatefulWidget {
  const PlaybackSection({super.key});

  @override
  ConsumerState<PlaybackSection> createState() => _PlaybackSectionState();
}

class _PlaybackSectionState extends ConsumerState<PlaybackSection> {
  bool _engineBusy = false;
  List<_SinkDevice>? _sinks;
  bool _sinksFailed = false;
  bool _sinkBusy = false;
  bool _showAllSinks = false;
  StreamSubscription<String>? _sinkFailSub;

  @override
  void initState() {
    super.initState();
    _loadSinks();
    _sinkFailSub = ref.read(playbackProvider.notifier).sinkFailures.listen((
      err,
    ) {
      if (!mounted) return;
      toast(
        context.l10n.settingsSinkChangedFailed(err: err),
        type: ToastType.error,
      );
    });
  }

  @override
  void dispose() {
    _sinkFailSub?.cancel();
    _sinkFailSub = null;
    super.dispose();
  }

  /// 供拆分到 part 的扩展方法触发重建（扩展不能直接调用受保护的 `setState`）。
  void _rebuild(VoidCallback fn) => setState(fn);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = context.l10n;
    final prefs = ref.watch(appPrefsProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildAudioSection(l10n, prefs),
        const SizedBox(height: 20),
        _buildSinkSection(scheme, l10n, prefs),
        const SizedBox(height: 20),
        _buildEngineSection(scheme, l10n, prefs),
        const SizedBox(height: 20),
        _buildMemorySection(l10n, prefs),
        const SizedBox(height: 20),
        _buildSessionMemorySection(l10n, prefs),
        const SizedBox(height: 20),
        _buildCloseSection(scheme, l10n, prefs),
        const SizedBox(height: 20),
        _buildSleepSection(l10n, prefs),
        const SizedBox(height: 20),
        _buildSpectrumSection(l10n, prefs),
        const SizedBox(height: 20),
        _buildExperienceSection(l10n, prefs),
        const SizedBox(height: 20),
        _buildSystemSection(l10n, prefs),
        const SizedBox(height: 20),
        _buildTransitionSection(l10n, prefs),
        const SizedBox(height: 20),
        _buildPlayerBackgroundSection(scheme, l10n, prefs),
        const SizedBox(height: 20),
        _buildCoverLayoutSection(scheme, l10n, prefs),
        const SizedBox(height: 20),
        _buildProgressSection(l10n, prefs),
      ],
    );
  }
}
