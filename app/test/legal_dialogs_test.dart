// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// 回归测试：关于页的长文（软件声明 / 隐私政策 / 字体署名 / 第三方开源许可）
// 以「点击按钮才展开」的弹窗呈现，且内容完整（含新增的开源许可章节与隐私政策
// 章节）、长文本滚动不溢出。

import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/l10n/generated/app_localizations.dart';
import 'package:archoera_mvsync/widgets/common/glass_surface.dart';
import 'package:archoera_mvsync/widgets/dialogs/legal_dialogs.dart';

void main() {
  Widget host(void Function(BuildContext) open) {
    return ProviderScope(
      child: MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('zh'),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => open(context),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> openDialog(
    WidgetTester tester,
    void Function(BuildContext) open,
  ) async {
    // 清掉上一测试遗留的 rootBundle 缓存 Future：跨 zone 的已缓存 Future 在
    // 新测试的 fake async 中不会完成，会导致弹窗加载卡住。
    rootBundle.clear();
    await tester.pumpWidget(host(open));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('software notices dialog: has open source license section and footer', (tester) async {
    await openDialog(tester, showSoftwareDeclarationDialog);
    expect(find.text('软件声明'), findsOneWidget);
    // 新增章节：开源许可与源代码。
    expect(find.textContaining('开源许可与源代码'), findsOneWidget);
    // 补充章节：未成年人使用。
    expect(find.textContaining('未成年人使用'), findsOneWidget);
    // 页脚。
    expect(find.textContaining('仅用于技术探索与研究'), findsOneWidget);
  });

  testWidgets('privacy policy dialog: has basic principles and contact us', (tester) async {
    await openDialog(tester, showPrivacyPolicyDialog);
    expect(find.text('隐私政策'), findsOneWidget);
    expect(find.textContaining('一、基本原则'), findsOneWidget);
    expect(find.textContaining('九、联系我们'), findsOneWidget);
    expect(find.textContaining('GitHub 仓库与 Issue'), findsOneWidget);
  });

  testWidgets('font credits dialog: wide screen widens on entry tap and shows body on the right', (tester) async {
    await openDialog(tester, showFontCreditsDialog);
    expect(find.text('字体署名'), findsOneWidget);
    // 简介列出全部内置字体（MiSans / Manrope 等）。
    expect(find.textContaining('MiSans'), findsWidgets);
    expect(find.textContaining('Manrope'), findsWidgets);
    // 条目列表按字体分开，不再把所有正文混在同一份文档里。
    expect(find.textContaining('MiSans Font Intellectual Property'), findsWidgets);
    expect(find.textContaining('SIL Open Font License 1.1'), findsWidgets);
    // 正文默认不显示。
    expect(find.textContaining('MiSans字体知识产权许可协议'), findsNothing);
    final dialogBefore = tester.getSize(find.byType(GlassDialogSurface));
    // 点开 MiSans 条目：弹窗展开宽度，左侧列表仍在，右侧非列表区域显示正文。
    await tester.tap(find.textContaining('MiSans Font Intellectual Property').last);
    // 动画中途宽度应处于起始与终值之间（不是瞬间跳变）。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final midWidth = tester.getSize(find.byType(GlassDialogSurface)).width;
    await tester.pumpAndSettle();
    expect(find.textContaining('MiSans字体知识产权许可协议'), findsWidgets);
    expect(find.text('返回'), findsNothing);
    final dialogAfter = tester.getSize(find.byType(GlassDialogSurface));
    expect(dialogAfter.width, greaterThan(dialogBefore.width));
    expect(midWidth, greaterThan(dialogBefore.width));
    expect(midWidth, lessThan(dialogAfter.width));
    // 列表仍在：再点 Manrope 条目会切换右侧正文。
    final manrope = find.text('Manrope').first;
    await tester.ensureVisible(manrope);
    await tester.pumpAndSettle();
    await tester.tap(manrope);
    await tester.pumpAndSettle();
    expect(find.textContaining('SIL OPEN FONT LICENSE'), findsWidgets);
    expect(find.textContaining('MiSans字体知识产权许可协议'), findsNothing);
    // 再点一次同一项收起正文并收回宽度。
    await tester.tap(find.text('Manrope').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('SIL OPEN FONT LICENSE'), findsNothing);
    expect(
      tester.getSize(find.byType(GlassDialogSurface)).width,
      dialogBefore.width,
    );
  });

  testWidgets('font credits dialog: portrait narrow view shows body and back button after entry tap', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await openDialog(tester, showFontCreditsDialog);
    // 竖屏下弹窗不超出窗口宽度。
    final surface = find.byType(GlassDialogSurface);
    expect(surface, findsOneWidget);
    expect(tester.getSize(surface).width, lessThanOrEqualTo(390));
    await tester.tap(find.textContaining('MiSans Font Intellectual Property').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('MiSans字体知识产权许可协议'), findsWidgets);
    expect(find.text('返回'), findsOneWidget);
    // 点返回回到列表。
    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();
    expect(find.textContaining('MiSans字体知识产权许可协议'), findsNothing);
    expect(find.textContaining('SIL Open Font License 1.1'), findsWidgets);
  });

  testWidgets('body switch keeps the legacy LicensePage slide-in and does not stack a fade-in', (tester) async {
    await openDialog(tester, showThirdPartyLicensesDialog);
    await tester.tap(find.textContaining('Apache-2.0').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('Apache License'), findsWidgets);

    // 切到另一条：动画进行中新正文自下向上滑入，旧正文已移除，且不叠加淡入。
    final unicode = find.textContaining('Unicode License v3').first;
    await tester.ensureVisible(unicode);
    await tester.pumpAndSettle();
    await tester.tap(unicode);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final slides = tester
        .widgetList<SlideTransition>(find.byType(SlideTransition))
        .map((w) => w.position.value)
        .where((o) => o.dy > 0)
        .toList();
    expect(slides, isNotEmpty, reason: 'new body should slide in from bottom to top');
    expect(slides.first.dy, lessThan(0.06));
    // 只滑入：不出现透明度过渡（旧版 FadeUpwards 的淡入已去掉）。
    final fades = tester
        .widgetList<FadeTransition>(find.byType(FadeTransition))
        .map((w) => w.opacity.value)
        .where((o) => o > 0 && o < 1)
        .toList();
    expect(fades, isEmpty, reason: 'slide-in only, no stacked fade-in');
    // 旧正文已立即移除，不同时布局两份长文本。
    expect(find.textContaining('Apache License'), findsNothing);
    await tester.pumpAndSettle();
    expect(find.textContaining('UNICODE LICENSE V3'), findsWidgets);
  });

  testWidgets('third party license dialog: grouped entry list shows license body on the right when opened', (tester) async {
    await openDialog(tester, showThirdPartyLicensesDialog);
    expect(find.text('第三方开源许可'), findsOneWidget);
    // 分组小标题。
    expect(find.text('随包原生依赖'), findsWidgets);
    // 条目行：许可标识为主标题、组件名为副标题。
    expect(find.textContaining('Apache-2.0'), findsWidgets);
    expect(find.textContaining('ToolGood.Words'), findsWidgets);
    expect(find.textContaining('FFmpeg'), findsWidgets);
    // 正文默认不显示。
    expect(find.textContaining('Apache License'), findsNothing);
    // 点开 Apache-2.0 分组条目后右侧显示完整许可正文，列表仍在。
    await tester.tap(find.textContaining('Apache-2.0').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('Apache License'), findsWidgets);
    expect(find.textContaining('ToolGood.Words'), findsWidgets);
    expect(find.text('返回'), findsNothing);
    // 再点一次收起正文。
    await tester.tap(find.textContaining('Apache-2.0').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('Apache License'), findsNothing);
    // 点开 Unicode License 条目查看正文。
    final unicode = find.textContaining('Unicode License v3').first;
    await tester.ensureVisible(unicode);
    await tester.pumpAndSettle();
    await tester.tap(unicode);
    await tester.pumpAndSettle();
    expect(find.textContaining('UNICODE LICENSE V3'), findsWidgets);
  });
}
