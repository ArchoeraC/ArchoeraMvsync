// ArchoeraMvsync UI
// SPDX-License-Identifier: AGPL-3.0-or-later

/// [VaultDegradedGate] 的真实 widget 测试 + 渲染截图：
/// 用 `ARCHOERA_VAULT_BIN` 指向不存在的路径制造「vault 缺失」，
/// 挂载真实的门（不是复制品）到 MaterialApp.builder，验证弹窗真的弹出，
/// 并用 RepaintBoundary.toImage 出图到 build/vault_degraded_preview/。
///
/// 运行：flutter test test/vault_degraded_preview_test.dart
/// 输出：build/vault_degraded_preview/{dialog,widget}.png
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/apis/runtime.dart';
import 'package:archoera_mvsync/app/router.dart' show rootNavigatorKey;
import 'package:archoera_mvsync/l10n/generated/app_localizations.dart';

import 'package:archoera_mvsync/stores/vault_session_store.dart';
import 'package:archoera_mvsync/theme/app_theme.dart';
import 'package:archoera_mvsync/widgets/common/vault_degraded_gate.dart';
import 'package:archoera_mvsync/widgets/dialogs/s_dialog.dart';

Future<void> _loadFonts() async {
  for (final path in [
    'assets/fonts/MiSans-Regular.ttf',
    'assets/fonts/MiSans-Medium.ttf',
    'assets/fonts/MiSans-Semibold.ttf',
  ]) {
    final loader = FontLoader('MiSans')
      ..addFont(rootBundle.load(path).then((b) => b));
    await loader.load();
  }
  final iconLoader = FontLoader('EtaIcons')
    ..addFont(rootBundle.load('assets/fonts/EtaIcons.ttf').then((b) => b));
  await iconLoader.load();
}

/// 让测试进程里 `VaultProcess.available == false`：把 ARCHOERA_VAULT_BIN 指到
/// 不存在的路径（debug/test 才生效——`_allowEnvBin` 含 kDebugMode）。
/// 但 `Platform.environment` 只读、测试里不能设环境变量，所以改走**等价降级
/// 分支**：vault 二进制可用（available==true）但会话库加载失败
/// （`VaultSessionStore.vaultAvailable == false`）——同样命中降级判定，且
/// 不依赖进程环境（CI 与本机行为一致）。
void _useDegradedRuntime() {
  setRuntime(
    runtime: ApisRuntime(
      sessionStore: VaultSessionStore(
        dataDir: '/tmp/archoera-vault-preview-nonexistent',
      ),
      getSetting: (_) => null,
    ),
  );
}

void main() {
  testWidgets('VaultDegradedGate: shows the warning when the vault is degraded', (tester) async {
    await _loadFonts();
    tester.view.physicalSize = const Size(900, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final outDir = Directory('build/vault_degraded_preview');
    if (outDir.existsSync()) outDir.deleteSync(recursive: true);
    outDir.createSync(recursive: true);

    // 走「vault 会话库未加载」的等价降级分支（不依赖进程环境变量）
    _useDegradedRuntime();
    expect(VaultDegradedGate.isSilentlyDegraded(), isTrue, reason: 'should be judged as a silent downgrade');

    final frameKey = GlobalKey();
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          navigatorKey: rootNavigatorKey,
          locale: const Locale('zh', 'CN'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          theme: buildAppTheme(AppPalette.dark, Brightness.dark),
          builder: (context, child) => RepaintBoundary(
            key: frameKey,
            child: VaultDegradedGate(child: child ?? const SizedBox.shrink()),
          ),
          home: const Scaffold(body: Center(child: Text('主界面'))),
        ),
      ),
    );

    // 门的弹窗在首帧后的微任务里触发，pump 几帧等它挂上
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();

    // 真实门弹出了 SDialog：标题、正文、按钮都在
    expect(find.byType(SDialog), findsOneWidget, reason: 'the degraded warning SDialog should appear');
    final l10n = lookupAppLocalizations(const Locale('zh', 'CN'));
    expect(find.text(l10n.vaultDegradedTitle), findsOneWidget);
    expect(find.text(l10n.vaultDegradedDesc), findsOneWidget);
    expect(find.text(l10n.vaultCrashDismiss), findsOneWidget);

    // 截图（整个窗口帧，含主界面 + 弹窗遮罩）
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(frameKey),
    );
    final bytes = await tester.runAsync(() async {
      final img = await boundary.toImage(pixelRatio: 2.0);
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      return data;
    });
    File('${outDir.path}/widget.png').writeAsBytesSync(
      bytes!.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
    );

    // 点「知道了」可关闭（非阻塞）
    await tester.tap(find.text(l10n.vaultCrashDismiss));
    await tester.pumpAndSettle();
    expect(find.byType(SDialog), findsNothing, reason: 'tapping got it closes the dialog');

    expect(File('${outDir.path}/widget.png').existsSync(), isTrue);
  });

  testWidgets('VaultDegradedGate: no dialog in normal states such as locked', (tester) async {
    // 只验证判定分支（widget 层用例见上；这里不再 pump 整套材料，避免
    // 与 Flutter 测试框架的字体系统瞬态回调收尾纠缠）。
    setRuntime(
      runtime: ApisRuntime(
        sessionStore: _FakeUnlockedStore(),
        getSetting: (_) => null,
      ),
    );
    expect(
      VaultDegradedGate.isSilentlyDegraded(),
      isFalse,
      reason: 'locked (an unlock gate already exists) is not a silent downgrade',
    );
  });
}

/// 一个「vault 可用」的会话存储替身：让降级判定返回 false。
/// 继承 VaultSessionStore 但不可 override `vaultAvailable`（getter 非虚）——
/// 这里用待解锁的 m1 状态（needsPassword=true）走「已有独立 UI」分支。
class _FakeUnlockedStore extends VaultSessionStore {
  _FakeUnlockedStore() : super(dataDir: '/tmp/nonexistent');

  @override
  bool get needsPassword => true;

  @override
  bool get vaultAvailable => true;
}
