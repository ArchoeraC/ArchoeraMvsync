// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 竖屏 / 紧凑布局的共用断点与判定。
///
/// 与播放页 `PlayerLayoutContext.isVertical` 同一判据：可用区域高大于宽即视为
/// 竖屏（竖屏扩展屏 / 纵向受限窗口）；宽度低于 [kCompactLayoutWidth] 的横向
/// 窄窗同样走紧凑排版，避免侧边栏与多列内容互相挤压。
library;

import 'dart:ui' show Size;

/// 紧凑布局宽度断点（逻辑像素）。
const double kCompactLayoutWidth = 720;

/// 手机竖屏档断点：主流手机竖屏逻辑宽度约 320–480dp，留出余量取 520。
/// 比 [kCompactLayoutWidth] 更细一档，用于收紧标题字号、卡片与游玩间距。
const double kPhoneLayoutWidth = 520;

/// 页面/弹窗内边距在窄宽下的取值。
const double kCompactPagePadding = 16;

/// 宽屏页面内边距。
const double kRegularPagePadding = 24;

/// 是否为竖向（高大于宽）。
bool isPortraitSize(Size size) => size.height > size.width;

/// 壳层是否使用竖屏/紧凑壳（底部导航栏、去掉侧边栏与悬浮播放条）。
bool usesCompactShell(Size size) =>
    isPortraitSize(size) || size.width < kCompactLayoutWidth;

/// 内容区（按约束宽度判断）是否按窄宽排版（单列/收起次要列）。
bool isNarrowContentWidth(double width) => width < kCompactLayoutWidth;

/// 内容宽是否处于手机竖屏档。
bool isPhoneWidth(double width) => width < kPhoneLayoutWidth;

/// 页面主标题字号：手机档收敛到 22，其余保持 26。
double pageTitleFontSize(double width) => isPhoneWidth(width) ? 22 : 26;

/// 页面标题区顶部间距：手机档略紧（14），其余 20。
double pageHeaderTopPadding(double width) => isPhoneWidth(width) ? 14 : 20;
