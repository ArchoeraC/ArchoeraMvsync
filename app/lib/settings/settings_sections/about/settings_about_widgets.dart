// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../settings_sections.dart';

/// 关于分类的私有辅助构建方法（环境信息行 / 致谢行 / 法律链接）。
///
/// 带 `SettingSection` / `SettingTile` 标题的入口仍留在主 part，保证设置
/// 搜索索引能扫描到（`about/` 目录已在生成器 `_sectionDirCategory` 登记）。
extension _AboutSectionWidgets on _AboutSectionState {
  /// 长文链接：下划线加粗文字，点击打开对应弹窗。
  ///
  /// [separated] 为真时在本链接前加一个「·」分隔符；分隔符与链接包在同一
  /// 子节点中，避免 Wrap 折行时分隔符被单独留在行尾。
  Widget _legalLink(
    String label,
    VoidCallback onTap, {
    bool separated = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final link = SStateLayer(
      onTap: onTap,
      borderRadius: BorderRadius.circular(4),
      stateColor: scheme.primary,
      excludeFromSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            decoration: TextDecoration.underline,
            decorationColor: scheme.primary.withValues(alpha: 0.6),
            color: scheme.primary,
          ),
        ),
      ),
    );
    if (!separated) return link;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 7),
          child: Text(
            '·',
            style: TextStyle(
              fontSize: 13,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
            ),
          ),
        ),
        link,
      ],
    );
  }

  /// 与 [_envRow] 相同布局，但值为任意控件（版本号 + 通道徽标）。
  Widget _envRowWidget(String label, Widget value) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 76,
            child: Text(
              label,
              style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
            ),
          ),
          Expanded(child: value),
        ],
      ),
    );
  }

  Widget _envRow(String label, String value) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 76,
            child: Text(
              label,
              style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: const TextStyle(fontSize: 13, height: 1.5),
            ),
          ),
        ],
      ),
    );
  }

  String _envText(AppLocalizations l10n) {
    final time = buildTimeLabel;
    final v = widget.version.isEmpty
        ? l10n.settingsVersionUnknown
        : '${widget.version} · ${ReleaseChannel.current.label}'
              '${time.isEmpty ? '' : ' · $time'}';
    return '${l10n.settingsEnvVersion}: $v\n'
        '${l10n.settingsEnvPlatform}: ${Platform.operatingSystem} '
        '${Platform.operatingSystemVersion}\n'
        '${l10n.settingsEnvRuntime}: Dart '
        '${Platform.version.split(' ').first}';
  }

  /// 特别致谢分组小标题（按类别，带主题色）。
  Widget _thanksGroupLabel(String label, ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 2),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: scheme.primary,
        ),
      ),
    );
  }

  /// 特别致谢条目：名称 + 许可证；点击复制该项目的链接（不打开网页）。
  Widget _thanksRow(_ThanksItem item, ColorScheme scheme) {
    return SStateLayer(
      onTap: () async {
        await Clipboard.setData(ClipboardData(text: item.url));
        if (!mounted) return;
        toast(
          context.l10n.toastCopied(label: item.name),
          type: ToastType.success,
          duration: const Duration(milliseconds: 1200),
        );
      },
      borderRadius: BorderRadius.circular(8),
      stateColor: scheme.onSurface,
      excludeFromSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        child: Row(
          children: [
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: item.name,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    if (item.license.isNotEmpty)
                      TextSpan(
                        text: '  ${item.license}',
                        style: TextStyle(
                          fontSize: 11,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              EtaIcons.link,
              size: 15,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
            ),
          ],
        ),
      ),
    );
  }
}
