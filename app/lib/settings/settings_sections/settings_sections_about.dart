// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../settings_sections.dart';

// ── 关于 ──────────────────────────────────────────────────────────────

/// 关于分类：版本（长按 10s 开启开发者模式，前 1.5s 不显示进度）+ 引擎/服务端
/// 说明 + 字体声明 + 免责声明。
///
/// 开发者长按逻辑（Timer/Stopwatch 计时与分类切换）由设置弹窗主 state
/// 持有，本组件通过回调接入并按需展示按住进度。「千万别点」入口默认不渲染，
/// 只有设置搜索输入暗号后（[eggUnlocked]）才出现在底部。
class AboutSection extends ConsumerStatefulWidget {
  const AboutSection({
    super.key,
    required this.version,
    required this.devHolding,
    required this.devHoldProgress,
    required this.eggUnlocked,
    required this.onDevHoldStart,
    required this.onDevHoldCancel,
  });

  final String version;
  final bool devHolding;
  final double devHoldProgress;

  /// 「千万别点」入口是否已解锁（设置搜索输入暗号后，本次弹窗内保持）。
  final bool eggUnlocked;
  final VoidCallback onDevHoldStart;
  final VoidCallback onDevHoldCancel;

  @override
  ConsumerState<AboutSection> createState() => _AboutSectionState();
}

class _AboutSectionState extends ConsumerState<AboutSection> {
  /// 项目 GitHub 仓库地址（仅展示 / 复制，不打开链接）。
  static const String _kRepoUrl = 'https://github.com/ArchoeraC/ArchoeraMvsync';

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildAppSection(scheme, l10n),
        const SizedBox(height: 12),
        // ── 环境信息（版本 / 平台 / 运行时，可一键复制）──────────────
        _buildEnvSection(scheme, l10n),
        const SizedBox(height: 12),
        // ── 社区与资讯（仅 GitHub 仓库地址，可复制）──────────────────
        _buildCommunitySection(l10n),
        const SizedBox(height: 12),
        // ── 特别致谢（按类别分组列出使用 / 参考的开源项目；点条目复制链接）──
        _buildThanksSection(scheme, l10n),
        const SizedBox(height: 12),
        // ── 法律与声明（软件声明 / 隐私政策 / 字体署名 / 第三方开源许可；长文收进弹窗）──
        // 一行内以引导语衔接若干文字链接，点击打开对应弹窗，避免撑开关于页；
        // 空间不足时 Wrap 自动折行。
        _buildLegalSection(scheme, l10n),
        if (widget.eggUnlocked) ...[
          const SizedBox(height: 20),
          // ── 彩蛋入口：解锁后底部居中「千万别点」按钮 → 弹出警告门 ──────
          // 解锁方式见 [kEasterEggUnlockQuery]（设置搜索框输入暗号）；界面上
          // 不提供任何提示。三个「确定」按钮执行同一批彩蛋（见 easter_egg/）。
          _buildEasterEggEntry(l10n),
          const SizedBox(height: 4),
        ],
      ],
    );
  }

  Widget _buildAppSection(ColorScheme scheme, AppLocalizations l10n) {
    return SettingSection(
      title: l10n.appName,
      note: l10n.settingsAboutDesc,
      children: [
        // 长按「版本」10 秒开启开发者模式（隐藏下载接口的入口）。
        // Listener 对鼠标按住 / 触摸长按通用；`opaque` 保证整块区域可命中
        // （触摸不漏）。前 1.5s 不显示进度，之后才反馈；无悬停提示、无光标变化。
        Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (_) => widget.onDevHoldStart(),
          onPointerUp: (_) => widget.onDevHoldCancel(),
          onPointerCancel: (_) => widget.onDevHoldCancel(),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SettingTile(
                icon: EtaIcons.musicOutline,
                title: l10n.settingsVersion,
                subtitle: widget.version.isEmpty
                    ? l10n.settingsVersionUnknown
                    : l10n.settingsVersionFormat(version: widget.version),
                // 官方构建徽标：二进制内水印验签通过才显示该图标；
                // 失败/缺失则不显示（无文字、无悬浮提示）。
                trailing: ref.watch(archoeraOfficialBuildProvider)
                    ? Icon(
                        EtaIcons.safetyCertificateOutline,
                        size: 18,
                        color: scheme.primary,
                      )
                    : const SizedBox.shrink(),
              ),
              if (widget.devHolding)
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: LinearProgressIndicator(
                      value: widget.devHoldProgress,
                      minHeight: 3,
                      backgroundColor: scheme.primary.withValues(alpha: 0.12),
                    ),
                  ),
                ),
            ],
          ),
        ),
        SettingTile(
          icon: EtaIcons.chipOutline,
          title: l10n.settingsAudioEngine,
          subtitle: l10n.settingsAudioEngineDesc,
          trailing: const SizedBox.shrink(),
        ),
        SettingTile(
          icon: EtaIcons.serverOutline,
          title: l10n.settingsSubsonicServer,
          subtitle: l10n.settingsSubsonicDesc,
          trailing: const SizedBox.shrink(),
        ),
      ],
    );
  }

  Widget _buildEnvSection(ColorScheme scheme, AppLocalizations l10n) {
    return SettingSection(
      title: l10n.settingsSectionEnvInfo,
      children: [
        if (widget.version.isEmpty)
          _envRow(l10n.settingsEnvVersion, l10n.settingsVersionUnknown)
        else
          _envRowWidget(
            l10n.settingsEnvVersion,
            // 版本 · 通道徽标 · 构建时间（仅 CI 手动派发 / Nightly 注入）。
            // 用 Wrap 而不是 Row：窄窗口下构建时间自动换行，不撑破设置页。
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SelectableText(
                  widget.version,
                  style: const TextStyle(fontSize: 13, height: 1.5),
                ),
                const ReleaseChannelBadge(),
                if (buildTimeLabel.isNotEmpty)
                  SelectableText(
                    buildTimeLabel,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        _envRow(
          l10n.settingsEnvPlatform,
          '${Platform.operatingSystem} '
          '${Platform.operatingSystemVersion}',
        ),
        _envRow(
          l10n.settingsEnvRuntime,
          'Dart ${Platform.version.split(' ').first}',
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 2, 14, 10),
          child: Align(
            alignment: Alignment.centerRight,
            child: SettingCopyButton(
              value: _envText(l10n),
              label: l10n.settingsSectionEnvInfo,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildCommunitySection(AppLocalizations l10n) {
    return SettingSection(
      title: l10n.settingsSectionCommunity,
      children: [
        SettingTile(
          icon: EtaIcons.serverOutline,
          title: l10n.settingsCommunityRepo,
          subtitle: _kRepoUrl,
          trailing: SettingCopyButton(
            value: _kRepoUrl,
            label: l10n.settingsCommunityRepo,
          ),
        ),
      ],
    );
  }

  Widget _buildThanksSection(ColorScheme scheme, AppLocalizations l10n) {
    return SettingSection(
      title: l10n.settingsSectionThanks,
      children: [
        for (final group in <(String, List<_ThanksItem>)>[
          (l10n.settingsThanksDesign, _kThanksDesign),
          (l10n.settingsThanksCore, _kThanksCore),
          (l10n.settingsThanksDecoder, _kThanksDecoder),
          (l10n.settingsThanksIcons, _kThanksIcons),
        ]) ...[
          _thanksGroupLabel(group.$1, scheme),
          for (final item in group.$2) _thanksRow(item, scheme),
        ],
      ],
    );
  }

  Widget _buildLegalSection(ColorScheme scheme, AppLocalizations l10n) {
    return SettingSection(
      title: l10n.settingsSectionLegal,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            runSpacing: 4,
            children: [
              Text(
                l10n.settingsLegalIntro,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.6,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.85),
                ),
              ),
              const SizedBox(width: 4),
              _legalLink(
                l10n.settingsSectionDeclaration,
                () => showSoftwareDeclarationDialog(context),
              ),
              _legalLink(
                l10n.settingsSectionPrivacy,
                () => showPrivacyPolicyDialog(context),
                separated: true,
              ),
              _legalLink(
                l10n.settingsSectionFontCredits,
                () => showFontCreditsDialog(context),
                separated: true,
              ),
              _legalLink(
                l10n.settingsSectionThirdPartyLicenses,
                () => showThirdPartyLicensesDialog(context),
                separated: true,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildEasterEggEntry(AppLocalizations l10n) {
    return Center(
      child: SButton(
        label: l10n.settingsNeverTap,
        icon: EtaIcons.alert,
        variant: SButtonVariant.error,
        onPressed: () => showEasterEggGate(context, ref: ref),
      ),
    );
  }
}
