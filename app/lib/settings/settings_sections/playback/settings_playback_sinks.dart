// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../settings_sections.dart';

extension _PlaybackSinkMethods on _PlaybackSectionState {
  Future<void> _loadSinks() async {
    List<_SinkDevice>? sinks;
    var failed = false;
    try {
      // 与播放会话串行（枚举会自建/拆除一个 context），并走**轻量**枚举：
      // ALSA 后端不逐设备开 PCM，避免打断正在播放的流。
      final raw = await AudioEngineProcess.runGated(
        () async => EngineBindings.instance.listSinks(),
      );
      sinks = raw == null ? null : _parseSinks(raw);
      if (sinks != null && sinks.isEmpty) sinks = null;
    } catch (_) {
      failed = true;
      sinks = null;
    }
    if (!mounted) return;
    _rebuild(() {
      _sinks = sinks;
      _sinksFailed = failed;
    });
  }

  _SinkDevice? _defaultDevice(List<_SinkDevice> sinks) {
    for (final d in sinks) {
      if (d.isDefault) return d;
    }
    return null;
  }

  _SinkDevice? _sinkById(List<_SinkDevice> sinks, String id) {
    if (id.isEmpty) return _defaultDevice(sinks);
    for (final d in sinks) {
      if (d.id == id) return d;
    }
    return null;
  }

  _SinkDevice? _firstGoodDevice(List<_SinkDevice> sinks) {
    for (final d in sinks) {
      if (d.isGood) return d;
    }
    return null;
  }

  Future<void> _selectSink(String id) async {
    if (_sinkBusy) return;
    if (id == ref.read(appPrefsProvider).sink) return;
    _rebuild(() => _sinkBusy = true);
    try {
      ref.read(appPrefsProvider.notifier).setOutputSink(id);
      await ref.read(playbackProvider.notifier).applyOutputSink(id);
    } finally {
      if (mounted) _rebuild(() => _sinkBusy = false);
    }
  }

  Future<void> _onChooseSink(String id) async {
    if (_sinkBusy) return;
    if (id == ref.read(appPrefsProvider).sink) return;
    final sinks = _sinks ?? const <_SinkDevice>[];
    final target = _sinkById(sinks, id);
    if (target != null && target.isCall) {
      final choice = await _confirmCallSink();
      if (!mounted) return;
      switch (choice) {
        case _CallSinkChoice.useQuality:
          final good = _firstGoodDevice(sinks);
          if (good != null) await _selectSink(good.id);
        case _CallSinkChoice.useCall:
          await _selectSink(id);
        case null:
          break;
      }
      return;
    }
    await _selectSink(id);
  }

  Future<void> _switchToGoodSink() async {
    final sinks = _sinks;
    if (sinks == null) return;
    final good = _firstGoodDevice(sinks);
    if (good != null) await _selectSink(good.id);
  }

  Future<_CallSinkChoice?> _confirmCallSink() {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final hasGood = (_firstGoodDevice(_sinks ?? const <_SinkDevice>[])) != null;
    return SDialog.show<_CallSinkChoice>(
      context,
      title: l10n.settingsOutputDeviceCallConfirmTitle,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: scheme.error.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: scheme.error.withValues(alpha: 0.35)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(EtaIcons.warning, size: 18, color: scheme.error),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                l10n.settingsOutputDeviceCallConfirmDesc,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.55,
                  color: scheme.onSurface,
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        SButton(
          label: l10n.commonCancel,
          variant: SButtonVariant.ghost,
          size: SButtonSize.small,
          onPressed: () => Navigator.of(context).pop(),
        ),
        if (hasGood)
          SButton(
            label: l10n.settingsOutputDeviceUseQuality,
            icon: EtaIcons.highQualityOutline,
            variant: SButtonVariant.primary,
            size: SButtonSize.small,
            onPressed: () =>
                Navigator.of(context).pop(_CallSinkChoice.useQuality),
          ),
        SButton(
          label: l10n.settingsOutputDeviceUseCall,
          icon: EtaIcons.phoneCallOutline,
          variant: SButtonVariant.error,
          size: SButtonSize.small,
          onPressed: () => Navigator.of(context).pop(_CallSinkChoice.useCall),
        ),
      ],
    );
  }

  ({String text, Color color}) _callBadge(
    ColorScheme scheme,
    AppLocalizations l10n,
  ) => (text: l10n.settingsOutputDeviceCallBadge, color: scheme.error);

  List<Widget> _buildSinkRows(
    ColorScheme scheme,
    AppLocalizations l10n,
    AppPrefs prefs,
  ) {
    final sinks = _sinks ?? const <_SinkDevice>[];
    final defaultDev = _defaultDevice(sinks);
    final neverExplicitAndDefaultCall =
        prefs.sink.isEmpty && defaultDev != null && defaultDev.isCall;
    return [
      ..._buildSinkStatusRows(
        scheme,
        l10n,
        prefs,
        sinks,
        defaultDev,
        neverExplicitAndDefaultCall,
      ),
      ..._buildSinkDeviceRows(scheme, l10n, prefs, sinks),
    ];
  }

  List<Widget> _buildSinkStatusRows(
    ColorScheme scheme,
    AppLocalizations l10n,
    AppPrefs prefs,
    List<_SinkDevice> sinks,
    _SinkDevice? defaultDev,
    bool neverExplicitAndDefaultCall,
  ) {
    final rows = <Widget>[];
    if (neverExplicitAndDefaultCall) {
      rows.add(
        _SinkDefaultCallBanner(
          onUseQuality: _firstGoodDevice(sinks) == null
              ? null
              : _switchToGoodSink,
        ),
      );
    }
    rows.add(
      _EngineOptionTile(
        icon: EtaIcons.speakerOutline,
        title: l10n.settingsOutputDeviceDefault,
        desc: l10n.settingsOutputDeviceDefaultDesc,
        badges: defaultDev != null && defaultDev.isCall
            ? [_callBadge(scheme, l10n)]
            : const [],
        selected: prefs.sink.isEmpty,
        busy: _sinkBusy,
        onTap: () => _onChooseSink(''),
      ),
    );
    if (defaultDev != null &&
        defaultDev.isCall &&
        !neverExplicitAndDefaultCall) {
      rows.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(EtaIcons.warning, size: 13, color: scheme.error),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  l10n.settingsOutputDeviceDefaultRowCallNote,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.4,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.85),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (_sinksFailed) {
      rows.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 2, 14, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                EtaIcons.alertOutline,
                size: 14,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  l10n.settingsOutputDeviceLoadFailed,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.4,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return rows;
  }

  List<Widget> _buildSinkDeviceRows(
    ColorScheme scheme,
    AppLocalizations l10n,
    AppPrefs prefs,
    List<_SinkDevice> sinks,
  ) {
    final rows = <Widget>[];
    // KDE 风格：默认只显示「可用/有用」设备；不可用/虚拟/monitor 折叠在
    // 「显示全部设备」下（当前选中项始终可见，避免选了却看不到）。
    final hiddenAll = sinks.where((d) => d.hidden).toList();
    final usable = sinks
        .where((d) => !d.hidden || d.isDefault || prefs.sink == d.id)
        .toList();
    final shown = _showAllSinks ? [...sinks] : usable;
    final sorted = shown
      ..sort((a, b) {
        // 可用/有用在前：隐藏项置后，通话/低质置后
        if (a.hidden != b.hidden) return a.hidden ? 1 : -1;
        if (a.isCall != b.isCall) return a.isCall ? 1 : -1;
        return 0;
      });
    for (final d in sorted) {
      // 轻量枚举不探测原生格式（rate/channels=0=未知）：不展示“0 Hz · 0 声道”。
      final fmt = (d.rate > 0 && d.channels > 0)
          ? l10n.settingsOutputDeviceFormat(channels: d.channels, rate: d.rate)
          : '';
      final desc = d.description.isNotEmpty
          ? (fmt.isEmpty ? d.description : '${d.description} · $fmt')
          : fmt;
      rows.add(
        _EngineOptionTile(
          icon: d.isCall
              ? EtaIcons.bluetooth
              : (d.hidden ? EtaIcons.eyeCloseOutline : EtaIcons.speakerOutline),
          title: d.name,
          desc: desc,
          badges: [
            if (d.isDefault)
              (
                text: l10n.settingsOutputDeviceDefaultTag,
                color: scheme.primary,
              ),
            if (d.isCall) _callBadge(scheme, l10n),
            if (d.unavailable)
              (
                text: l10n.settingsOutputDeviceUnavailable,
                color: scheme.onSurfaceVariant,
              )
            else if (d.isVirtual)
              (
                text: l10n.settingsOutputDeviceVirtualTag,
                color: scheme.onSurfaceVariant,
              ),
          ],
          selected: prefs.sink == d.id,
          busy: _sinkBusy,
          onTap: () => _onChooseSink(d.id),
        ),
      );
      if (prefs.sink == d.id && d.isCall) {
        rows.add(const _SinkHfpNote());
        rows.add(const _A2dpGuideBlock());
      }
    }
    if (hiddenAll.isNotEmpty) {
      rows.add(_buildSinkToggleRow(l10n, hiddenAll.length));
    }
    return rows;
  }

  Widget _buildSinkToggleRow(AppLocalizations l10n, int hiddenCount) {
    return _EngineOptionTile(
      icon: _showAllSinks ? EtaIcons.upSmall : EtaIcons.downSmall,
      title: _showAllSinks
          ? l10n.settingsOutputDeviceHideUnused
          : l10n.settingsOutputDeviceShowAll(count: hiddenCount),
      desc: '',
      badges: const [],
      selected: false,
      busy: false,
      onTap: () => _rebuild(() => _showAllSinks = !_showAllSinks),
    );
  }
}
