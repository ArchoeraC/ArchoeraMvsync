// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 关于页的长文弹窗：软件声明 / 隐私政策 / 字体署名 / 第三方开源许可。
///
/// 它们原本直接内联在关于页，篇幅很长会撑开页面；改为「点按钮才展开」的
/// 弹窗（复用 [SDialog] 的可滚动内容区）。文案来自 ARB，目前仅 zh_CN 为
/// 最新版本，其余语言待维护者补齐（缺失键会回退模板文案）。
///
/// 「字体署名」与「第三方开源许可」借鉴 Flutter `LicensePage` 的条目化排版：
/// 弹窗先列出条目（按许可分组 / 按字体分开），点某一条在列表内**就地展开**
/// 许可正文（再点收起），避免把全部法定文本混在一份长文档里，也不强制换页。
/// 宽屏下展开时弹窗向两侧加宽，正文显示在列表右侧的非列表区域；竖屏 / 窄窗
/// 下改为在同一位置展示正文并提供「返回」。
///
/// 正文切换动画沿用旧版 `LicensePage` 的 `FadeUpwardsPageTransitionsBuilder`
/// （500ms 上滑淡入），作为对已废弃旧版本的致敬。
library;

import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../licenses/bundled_font_licenses.dart';
import '../../licenses/bundled_third_party_licenses.dart';
import '../common/anim.dart';
import '../common/press_feedback.dart';
import '../common/smooth_wheel_scroll_controller.dart';
import '../layout/adaptive_layout.dart';
import 's_dialog.dart';

import 'package:archoera_mvsync/eta/icon/eta_icons.dart';

/// 打开「软件声明」弹窗。
Future<void> showSoftwareDeclarationDialog(BuildContext context) {
  final l10n = context.l10n;
  return _showDocument(
    context,
    title: l10n.settingsSectionDeclaration,
    intro: l10n.settingsDeclineText,
    sections: [
      (l10n.settingsDecline1Title, l10n.settingsDecline1Body),
      (l10n.settingsDeclineLicenseTitle, l10n.settingsDeclineLicenseBody),
      (l10n.settingsDecline2Title, l10n.settingsDecline2Body),
      (l10n.settingsDecline3Title, l10n.settingsDecline3Body),
      (l10n.settingsDecline4Title, l10n.settingsDecline4Body),
      (l10n.settingsDeclineLoginTitle, l10n.settingsDeclineLoginBody),
      (l10n.settingsDeclineThirdPartyTitle, l10n.settingsDeclineThirdPartyBody),
      (l10n.settingsDeclineMinorTitle, l10n.settingsDeclineMinorBody),
      (l10n.settingsDecline5Title, l10n.settingsDecline5Body),
    ],
    footer: l10n.settingsDeclineFooter,
  );
}

/// 打开「隐私政策」弹窗。
Future<void> showPrivacyPolicyDialog(BuildContext context) {
  final l10n = context.l10n;
  return _showDocument(
    context,
    title: l10n.settingsSectionPrivacy,
    intro: l10n.settingsPrivacyIntro,
    sections: [
      (l10n.settingsPrivacy1Title, l10n.settingsPrivacy1Body),
      (l10n.settingsPrivacy2Title, l10n.settingsPrivacy2Body),
      (l10n.settingsPrivacy3Title, l10n.settingsPrivacy3Body),
      (l10n.settingsPrivacy4Title, l10n.settingsPrivacy4Body),
      (l10n.settingsPrivacy5Title, l10n.settingsPrivacy5Body),
      (l10n.settingsPrivacy6Title, l10n.settingsPrivacy6Body),
      (l10n.settingsPrivacy7Title, l10n.settingsPrivacy7Body),
      (l10n.settingsPrivacy8Title, l10n.settingsPrivacy8Body),
      (l10n.settingsPrivacy9Title, l10n.settingsPrivacy9Body),
    ],
    footer: l10n.settingsPrivacyFooter,
  );
}

/// 打开「字体署名」弹窗（本地化简介 + 字体条目列表，点条目查看完整官方许可正文）。
Future<void> showFontCreditsDialog(BuildContext context) async {
  final l10n = context.l10n;
  final sections = await loadBundledFontLicenseSections();
  if (!context.mounted) return;
  return _showBrowser(
    context,
    title: l10n.settingsSectionFontCredits,
    intro: l10n.settingsFontCreditsText,
    groups: [
      _LicenseGroup(
        label: '',
        entries: [
          for (final (title, body) in sections) _entryFromTitle(title, body),
        ],
      ),
    ],
  );
}

/// 打开「第三方开源许可」弹窗（本地化简介 + 分组条目列表，点条目查看许可正文）。
///
/// 两组正文在打开时才加载（`Future.wait` 并发）：随包原生依赖静态登记并按许可
/// 分组；pub 依赖则运行时聚合 Flutter 的 [LicenseRegistry]。法定文本不翻译。
Future<void> showThirdPartyLicensesDialog(BuildContext context) async {
  final l10n = context.l10n;
  final results = await Future.wait([
    loadBundledThirdPartyLicenseSections(),
    loadFlutterPackageLicenseSections(),
  ]);
  if (!context.mounted) return;
  final native = results[0];
  final packages = results[1];
  return _showBrowser(
    context,
    title: l10n.settingsSectionThirdPartyLicenses,
    intro: l10n.settingsThirdPartyLicensesText,
    groups: [
      if (native.isNotEmpty)
        _LicenseGroup(
          label: l10n.settingsThirdPartyNative,
          entries: [
            for (final (title, body) in native) _entryFromTitle(title, body),
          ],
        ),
      if (packages.isNotEmpty)
        _LicenseGroup(
          label: l10n.settingsThirdPartyPackages,
          entries: [
            for (final (title, body) in packages)
              _LicenseEntry(title: title, body: body),
          ],
        ),
    ],
  );
}

/// 列表中的一条许可：标题 +（可选）副标题 + 正文。
class _LicenseEntry {
  const _LicenseEntry({required this.title, this.subtitle, required this.body});

  final String title;
  final String? subtitle;
  final String body;
}

/// 列表中的一组许可（可选分组小标题，空串表示不显示）。
class _LicenseGroup {
  const _LicenseGroup({required this.label, required this.entries});

  final String label;
  final List<_LicenseEntry> entries;
}

/// 把 `「许可标识」—「组件 / 说明」` 形式的标题拆成主标题与副标题；
/// 不含分隔符时整段作为主标题。
_LicenseEntry _entryFromTitle(String title, String body) {
  const sep = ' — ';
  final index = title.indexOf(sep);
  if (index < 0) return _LicenseEntry(title: title, body: body);
  return _LicenseEntry(
    title: title.substring(0, index),
    subtitle: title.substring(index + sep.length),
    body: body,
  );
}

/// 弹出「条目列表 → 点开查看正文」的许可浏览器。
Future<void> _showBrowser(
  BuildContext context, {
  required String title,
  required String intro,
  required List<_LicenseGroup> groups,
}) {
  return showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.5),
    useRootNavigator: false,
    builder: (_) =>
        _LicenseBrowser(title: title, intro: intro, groups: groups),
  );
}

/// 许可浏览器：分组条目列表 + 正文面板。
///
/// - 宽屏：点条目后弹窗**向两侧展开宽度**，左侧列表、右侧非列表区域显示正文；
///   点另一条切换正文，再点同一条或点关闭收起。
/// - 竖屏 / 窄窗：弹窗已占满可用宽度，点条目后在同一位置显示正文并提供返回，
///   避免左右分栏被挤压。
class _LicenseBrowser extends StatefulWidget {
  const _LicenseBrowser({
    required this.title,
    required this.intro,
    required this.groups,
  });

  final String title;
  final String intro;
  final List<_LicenseGroup> groups;

  @override
  State<_LicenseBrowser> createState() => _LicenseBrowserState();
}

class _LicenseBrowserState extends State<_LicenseBrowser> {
  static const double _collapsedWidth = 560;
  static const double _expandedWidth = 880;
  static const double _listPaneWidth = 300;

  _LicenseEntry? _selected;

  void _toggle(_LicenseEntry entry) {
    setState(() => _selected = _selected == entry ? null : entry);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final window = MediaQuery.sizeOf(context);
    final compact = usesCompactShell(window);
    final selected = _selected;
    final expanded = selected != null && !compact;

    final actions = [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(l10n.commonClose),
      ),
    ];

    // 两个状态共用同一个内容高度上限：列表按内容自适应（超出时在内部滚动），
    // 展开后左右分栏固定占满该高度；外层 AnimatedSize 让高度变化平滑过渡，
    // 不会在点开的瞬间突然跳高 / 跳矮。
    final paneHeight = compact
        ? (window.height - 190).clamp(200.0, double.infinity)
        : (window.height - 240).clamp(240.0, 560.0);

    final Widget content;
    if (selected == null) {
      content = ConstrainedBox(
        constraints: BoxConstraints(maxHeight: paneHeight),
        child: SmoothWheelScrollScope(
          builder: (context, controller) => SingleChildScrollView(
            controller: controller,
            child: _buildList(context, compact: compact),
          ),
        ),
      );
    } else if (expanded) {
      content = SizedBox(
        height: paneHeight,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: _listPaneWidth,
              child: SmoothWheelScrollScope(
                builder: (context, controller) => SingleChildScrollView(
                  controller: controller,
                  child: _buildList(context, compact: false),
                ),
              ),
            ),
            const SizedBox(width: 16),
            VerticalDivider(
              width: 1,
              thickness: 1,
              color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.25),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: SmoothWheelScrollScope(
                builder: (context, controller) => SingleChildScrollView(
                  controller: controller,
                  child: _detailSwitcher(context, selected, showBack: false),
                ),
              ),
            ),
          ],
        ),
      );
    } else {
      content = ConstrainedBox(
        constraints: BoxConstraints(maxHeight: paneHeight),
        child: SmoothWheelScrollScope(
          builder: (context, controller) => SingleChildScrollView(
            controller: controller,
            child: _detailSwitcher(context, selected, showBack: true),
          ),
        ),
      );
    }

    return SDialog(
      title: widget.title,
      width: expanded ? _expandedWidth : _collapsedWidth,
      scrollable: false,
      actions: actions,
      child: AnimatedSize(
        duration: animDuration(context, const Duration(milliseconds: 320)),
        curve: Curves.easeInOutCubic,
        alignment: Alignment.topCenter,
        child: content,
      ),
    );
  }

  /// 正文切换动画：沿用旧版 `LicensePage` 的向上滑入，但**只保留滑入**——
  /// 旧正文立即移除，新正文自下向上滑入（不做淡入 / 旧内容淡出，避免同时布局
  /// 两份长文本导致卡顿）。性能模式下直切。
  Widget _detailSwitcher(
    BuildContext context,
    _LicenseEntry entry, {
    required bool showBack,
  }) {
    return _SlideInDetailSwitcher(
      entry: entry,
      showBack: showBack,
      builder: (context, entry) =>
          _buildDetail(context, entry, showBack: showBack),
    );
  }

  Widget _buildList(BuildContext context, {required bool compact}) {
    final scheme = Theme.of(context).colorScheme;
    const base = TextStyle(fontSize: 12.5, height: 1.75);
    final bodyColor = scheme.onSurfaceVariant.withValues(alpha: 0.88);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.intro.isNotEmpty)
          Text.rich(
            TextSpan(children: _emphasis(widget.intro, scheme, base)),
            style: base.copyWith(color: bodyColor),
          ),
        for (final group in widget.groups) ...[
          if (group.label.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 14, bottom: 2),
              child: Text(
                group.label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: scheme.primary,
                ),
              ),
            ),
          for (final entry in group.entries)
            _LicenseRow(
              entry: entry,
              selected: identical(entry, _selected),
              showChevron: compact,
              onTap: () => _toggle(entry),
            ),
        ],
      ],
    );
  }

  Widget _buildDetail(
    BuildContext context,
    _LicenseEntry entry, {
    Key? key,
    bool showBack = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = context.l10n;
    const base = TextStyle(fontSize: 12.5, height: 1.75);
    final bodyColor = scheme.onSurfaceVariant.withValues(alpha: 0.88);
    final body = entry.body.trim();
    return Column(
      key: key,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showBack)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: TextButton.icon(
              onPressed: () => setState(() => _selected = null),
              icon: Icon(EtaIcons.arrowLeft, size: 16),
              label: Text(l10n.commonBack),
              style: TextButton.styleFrom(
                foregroundColor: scheme.onSurfaceVariant,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ),
        Text(
          entry.title,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: scheme.onSurface,
          ),
        ),
        if (entry.subtitle != null && entry.subtitle!.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            entry.subtitle!,
            style: TextStyle(
              fontSize: 12,
              height: 1.5,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
            ),
          ),
        ],
        const SizedBox(height: 12),
        Text.rich(
          TextSpan(children: _emphasis(body, scheme, base)),
          style: base.copyWith(color: bodyColor),
        ),
      ],
    );
  }
}

/// 只做「滑入」的正文切换容器：条目变化时旧内容立即移除，新内容自下向上
/// 滑入（约 6% 位移 + 短时 easeOutCubic）。不叠加淡入、不同时保留旧内容，
/// 避免两份长文本同时布局 / 合成造成卡顿；性能模式下直切。
class _SlideInDetailSwitcher extends StatefulWidget {
  const _SlideInDetailSwitcher({
    required this.entry,
    required this.showBack,
    required this.builder,
  });

  final _LicenseEntry entry;
  final bool showBack;
  final Widget Function(BuildContext context, _LicenseEntry entry) builder;

  @override
  State<_SlideInDetailSwitcher> createState() => _SlideInDetailSwitcherState();
}

class _SlideInDetailSwitcherState extends State<_SlideInDetailSwitcher>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
  );
  late final Animation<Offset> _offset = Tween<Offset>(
    begin: const Offset(0, 0.06),
    end: Offset.zero,
  ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (noAnim(context)) {
      _controller.value = 1;
    } else if (_controller.value == 0 && !_controller.isAnimating) {
      _controller.forward();
    }
  }

  @override
  void didUpdateWidget(covariant _SlideInDetailSwitcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.entry, widget.entry)) {
      if (noAnim(context)) {
        _controller.value = 1;
      } else {
        _controller.forward(from: 0);
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SlideTransition(
      position: _offset,
      child: widget.builder(context, widget.entry),
    );
  }
}

/// 许可条目行：主标题 + 可选副标题；选中态高亮，窄屏带箭头。
class _LicenseRow extends StatelessWidget {
  const _LicenseRow({
    required this.entry,
    required this.selected,
    required this.showChevron,
    required this.onTap,
  });

  final _LicenseEntry entry;
  final bool selected;
  final bool showChevron;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SStateLayer(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      stateColor: scheme.onSurface,
      selected: selected,
      excludeFromSemantics: true,
      child: AnimatedContainer(
        duration: animDuration(context, const Duration(milliseconds: 180)),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
        decoration: BoxDecoration(
          color: selected
              ? scheme.primary.withValues(alpha: 0.10)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: selected ? scheme.primary : scheme.onSurface,
                    ),
                  ),
                  if (entry.subtitle != null &&
                      entry.subtitle!.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      entry.subtitle!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (showChevron) ...[
              const SizedBox(width: 8),
              Icon(
                EtaIcons.rightSmall,
                size: 18,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 弹出长文弹窗（标题 + 引言 + 分节 + 可选页脚）。
Future<void> _showDocument(
  BuildContext context, {
  required String title,
  required String intro,
  required List<(String, String)> sections,
  String? footer,
}) {
  return SDialog.show<void>(
    context,
    title: title,
    width: 560,
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.l10n.commonClose),
      ),
    ],
    child: _LegalDocument(intro: intro, sections: sections, footer: footer),
  );
}

/// 长文正文：引言 + 若干「小标题 + 正文」段落 + 页脚。
///
/// 正文支持 `**强调**`（成对星号内文本加粗为正文色），避免长段落全灰。
class _LegalDocument extends StatelessWidget {
  const _LegalDocument({
    required this.intro,
    required this.sections,
    this.footer,
  });

  final String intro;
  final List<(String, String)> sections;
  final String? footer;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    const base = TextStyle(fontSize: 12.5, height: 1.75);
    final bodyColor = scheme.onSurfaceVariant.withValues(alpha: 0.88);
    final titleColor = scheme.onSurface;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (intro.isNotEmpty)
          Text.rich(
            TextSpan(children: _emphasis(intro, scheme, base)),
            style: base.copyWith(color: bodyColor),
          ),
        for (final (title, body) in sections)
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: title,
                    style: base.copyWith(
                      fontWeight: FontWeight.w700,
                      color: titleColor,
                    ),
                  ),
                  ..._emphasis(body, scheme, base),
                ],
              ),
              style: base.copyWith(color: bodyColor),
            ),
          ),
        if (footer != null && footer!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Text(
              footer!,
              style: TextStyle(
                fontSize: 11.5,
                height: 1.6,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
              ),
            ),
          ),
      ],
    );
  }
}

/// 把 `**文本**` 解析为加粗 span（奇数段为强调），其余按默认正文样式。
List<InlineSpan> _emphasis(String text, ColorScheme scheme, TextStyle base) {
  final parts = text.split('**');
  return [
    for (var i = 0; i < parts.length; i++)
      if (parts[i].isNotEmpty)
        TextSpan(
          text: parts[i],
          style: i.isOdd
              ? base.copyWith(
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                )
              : null,
        ),
  ];
}
