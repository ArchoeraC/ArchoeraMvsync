// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../settings_sections.dart';

extension _PlaybackActions on _PlaybackSectionState {
  Future<void> _selectEngine(String engine) async {
    if (_engineBusy || engine == ref.read(appPrefsProvider).engine) return;
    _rebuild(() => _engineBusy = true);
    try {
      ref.read(appPrefsProvider.notifier).setEngine(engine);
      if (!mounted) return;
      if (await _promptRestartAfterEngineChange() && mounted) {
        await _restartApp();
      }
    } finally {
      if (mounted) _rebuild(() => _engineBusy = false);
    }
  }

  Future<bool> _promptRestartAfterEngineChange() async {
    final l10n = context.l10n;
    final res = await SDialog.show<bool>(
      context,
      title: l10n.settingsEngineRestartTitle,
      description: l10n.settingsEngineRestartDesc,
      child: const SizedBox.shrink(),
      actions: [
        SButton(
          label: l10n.settingsEngineRestartLater,
          variant: SButtonVariant.secondary,
          size: SButtonSize.small,
          onPressed: () => Navigator.of(context).pop(false),
        ),
        SButton(
          label: l10n.settingsEngineRestartNow,
          icon: EtaIcons.refreshAnticlockwise,
          variant: SButtonVariant.primary,
          size: SButtonSize.small,
          onPressed: () => Navigator.of(context).pop(true),
        ),
      ],
    );
    return res == true;
  }

  Future<void> _restartApp() async {
    try {
      await Process.start(
        Platform.resolvedExecutable,
        Platform.executableArguments,
        mode: ProcessStartMode.detached,
      );
    } catch (e) {
      Log.e('engine', 'restart app failed (please restart manually): $e');
    }
    await quitApplication(ref);
  }

  Future<void> _pickMemoryLimitMb(int currentMb) async {
    final ctrl = TextEditingController(text: '$currentMb');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final l10n = ctx.l10n;
        return AlertDialog(
          title: Text(l10n.settingsMemoryLimitTitle),
          content: TextField(
            controller: ctrl,
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(hintText: l10n.settingsMemoryLimitHint),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(l10n.settingsMemoryCancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(l10n.settingsMemoryConfirm),
            ),
          ],
        );
      },
    );
    final v = int.tryParse(ctrl.text.trim());
    if (ok == true && v != null && v >= 1) {
      ref
          .read(appPrefsProvider.notifier)
          .setEngineMemory(
            policy: 'limit',
            limitMb: v.clamp(1, 1 << 18).toInt(),
          );
    }
  }

  /// 选择「无上限」：先弹显式内存过载警告，确认后才生效。
  Future<void> _pickMemoryUnlimited() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final l10n = ctx.l10n;
        return AlertDialog(
          title: Text(l10n.settingsMemoryUnlimitedWarnTitle),
          content: Text(l10n.settingsMemoryUnlimitedWarnBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(l10n.settingsMemoryCancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(l10n.settingsMemoryConfirm),
            ),
          ],
        );
      },
    );
    if (ok == true) {
      ref.read(appPrefsProvider.notifier).setEngineMemory(policy: 'unlimited');
    }
  }

  /// 编辑睡眠定时快捷预设（弹窗返回后落盘）。
  Future<void> _editSleepTimerPresets() async {
    final current = ref.read(appPrefsProvider).sleepTimerPresets;
    final next = await showSleepTimerPresetsDialog(context, current);
    if (next == null || !mounted) return;
    ref.read(appPrefsProvider.notifier).setSleepTimerPresets(next);
  }
}
