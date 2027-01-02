// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async' show Timer, unawaited;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme_provider.dart';
import '../../services/netease/netease_api.dart';
import '../../services/platform/window_decor.dart';
import '../../services/source/media_request_headers.dart';
import '../../services/source/source_platform.dart';
import '../../services/playback/playback_notifier.dart';
import '../../services/weather/weather_notifier.dart';
import '../../settings/settings_dialog.dart';
import '../../stores/app_prefs.dart';
import '../../stores/player_route_animation.dart';
import '../../stores/providers.dart';
import '../../stores/shell_page_state.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../l10n/l10n.dart';
import '../common/smooth_wheel_scroll_controller.dart';
import '../dialogs/kugou_login_button.dart';
import '../dialogs/kuwo_login_dialog.dart';
import '../dialogs/bilibili_login_dialog.dart';
import '../dialogs/netease_login_dialog.dart';
import '../dialogs/qqmusic_login_dialog.dart';
import '../dialogs/track_list_dialog.dart';
import '../player/s_controls.dart';
import '../common/anim.dart';
import '../common/glass_blur.dart';
import '../common/press_feedback.dart';
import '../common/toast.dart';
import 'adaptive_layout.dart';
import 'window_controls.dart';

import 'package:archoera_mvsync/eta/icon/eta_icons.dart';

part 'nav_header/nav_header_accounts.dart';
part 'nav_header/nav_header_build.dart';
part 'nav_header/nav_header_menu_rows.dart';
part 'nav_header/nav_header_search_dropdown.dart';
part 'nav_header/nav_header_search_history.dart';
part 'nav_header/nav_header_search_panel.dart';
part 'nav_header/nav_header_search_results.dart';
part 'nav_header/nav_header_view.dart';
part 'nav_header/nav_header_weather.dart';
part 'nav_header/nav_header_window_controls.dart';

/// 顶部导航栏（对齐原项目 NavHeader.vue）。
///
/// 布局：返回 / 全局搜索框（SInput，回车跳搜索页）/（弹性留白）/ 用户 /
/// 齿轮下拉（主题循环 light→dark→system + 全局设置占位）。
/// 窗口装饰设为 `borderless` 时，右端并入窗口按钮（最小化/最大化/关闭），
/// 整行空白处可拖动窗口（对齐 SPlayer-Next 的 WindowControls）；其余方案
/// 由系统标题栏或自绘标题条接管。
class NavHeader extends ConsumerStatefulWidget {
  const NavHeader({super.key});

  @override
  ConsumerState<NavHeader> createState() => _NavHeaderState();
}

class _NavHeaderState extends ConsumerState<NavHeader>
    with
        TickerProviderStateMixin,
        _NavHeaderSearchPanel,
        _NavHeaderWindowControls {
  @override
  void initState() {
    super.initState();
    _initSearchPanel();
  }

  @override
  void dispose() {
    _disposeWindowControls();
    _disposeSearchPanel();
    super.dispose();
  }

  /// 返回：优先 pop 栈内页面（全屏播放器 / 流媒体详情），否则直接回主页。
  /// 注意：go_router 的分支切换（顶栏搜索 context.go('/search')）不产生
  /// 可 pop 的历史，这里统一回落主页，不做复杂的来处跟踪。
  void _handleBack(BuildContext context) {
    if (context.canPop()) {
      context.pop();
      return;
    }
    context.go('/');
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // provider（真值）→ 输入框：仅在文本不一致时回灌（正常输入不打断光标 /
    // 输入法组词；搜索页按路由 `?q=` 回写时跟随）。
    ref.listen(navSearchQueryProvider, (_, next) {
      final value = next ?? '';
      if (_searchCtrl.text == value) return;
      _searchCtrl.value = TextEditingValue(
        text: value,
        selection: TextSelection.collapsed(offset: value.length),
      );
    });
    // 播放页展开（壳内容即将停绘）→ 收起搜索下拉（浮层不在壳内，
    // 不随停绘；见 [_onPlayerRouteExpand]）。
    ref.listen(
      playerRouteAnimationProvider,
      (_, next) => _bindPlayerRouteAnim(next),
    );
    // 无边框方案：窗口按钮并入顶栏，整行作为拖动区域（交互控件优先命中，
    // 等价 SPlayer-Next 的 drag / no-drag 分区）。
    final borderless =
        ref.watch(appPrefsProvider.select((p) => p.windowDecor)) ==
        WindowDecor.borderless;
    // 自动隐藏窗口按钮（可选项，默认关）：隐藏时头像/菜单右移填满空位。
    final autoHideControls =
        borderless &&
        ref.watch(appPrefsProvider.select((p) => p.autoHideWindowControls));
    final controlsHidden = autoHideControls && !_windowControlsShown;
    final searchField = KeyedSubtree(
      key: _searchFieldKey,
      child: TapRegion(
        groupId: _searchTapGroup,
        onTapOutside: (_) => _searchFocus.unfocus(),
        child: _NavHeaderSearchField(
          layerLink: _searchLayerLink,
          widthAnimation: _widthCtrl,
          collapsedWidth: _searchCollapsedWidth,
          expandedWidth: _searchExpandedWidth,
          searchFocus: _searchFocus,
          searchCtrl: _searchCtrl,
          hintText: l10n.navHeaderSearchHint,
          onChanged: _onSearchChanged,
          onSubmitted: _submitSearch,
          onTapOutside: (_) {},
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = isNarrowContentWidth(constraints.maxWidth);
        final phone = isPhoneWidth(constraints.maxWidth);
        final row = Row(
          children: [
            // 返回（pop 栈内页面优先，否则回主页；恒可点，不随
            // go_router 分支历史禁用）
            IconButton(
              tooltip: l10n.commonBack,
              onPressed: () => _handleBack(context),
              icon: const Icon(EtaIcons.leftSmall, size: 22),
            ),
            if (compact) ...[
              const SizedBox(width: 4),
              // 窄宽：搜索框吃掉剩余宽度，避免固定宽与右侧工具组互相挤压。
              Expanded(child: searchField),
              const SizedBox(width: 4),
            ] else ...[
              const SizedBox(width: 8),
              searchField,
              const Spacer(),
            ],
            // 天气 + 账号头像 + 菜单：自动隐藏窗口按钮时**整组**右移，填补按钮
            // 让出的空间（按钮仍保留占位，只做透明度/平移，不触发重新布局）。
            _NavHeaderRightCluster(
              shift: controlsHidden ? _windowControlsSlotWidth : 0,
              compact: compact,
            ),
            if (borderless)
              _NavHeaderWindowControlsSlot(
                controlsHidden: controlsHidden,
                autoHideControls: autoHideControls,
                onShow: _showWindowControls,
                onHide: _scheduleHideWindowControls,
              ),
          ],
        );
        return SizedBox(
          height: phone ? 56 : 64,
          child: Stack(
            children: [
              Positioned.fill(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: borderless ? WindowDragArea(child: row) : row,
                ),
              ),
              // 右上角热区：覆盖顶栏顶部窄边（含手势条）。悬停或向下拖动
              // 都可唤出按钮；手势唤出后会额外保留一段时间供点击。
              if (autoHideControls)
                Positioned(
                  top: 0,
                  right: 0,
                  width: _windowControlsTriggerWidth,
                  height: _windowControlsTriggerHeight,
                  child: _NavHeaderWindowControlsTrigger(
                    controlsHidden: controlsHidden,
                    onShow: _showWindowControls,
                    onHide: _scheduleHideWindowControls,
                    onDragUpdate: _onWindowControlsDragUpdate,
                    onDragEnd: _onWindowControlsDragEnd,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
