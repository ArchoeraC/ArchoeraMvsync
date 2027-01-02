// ArchoeraMvsync UI
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 原生库完整性状态行的渲染预览：用 Flutter 自带 RepaintBoundary.toImage
/// 把「安全」卡片在四种状态下的样子真实画出来，存到 build/integrity_preview/。
///
/// 运行：flutter test test/integrity_status_preview_test.dart
/// 输出：build/integrity_preview/{signed,hash_only,missing,tampered}.png
///
/// 这是**开发期预览**（不是 golden 断言，无像素基线），用来肉眼核对排版与
/// 配色；不依赖外部网络与真实安装包。
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/eta/icon/eta_icons.dart';
import 'package:archoera_mvsync/services/native_integrity.dart';
import 'package:archoera_mvsync/settings/settings_widgets.dart';
import 'package:archoera_mvsync/theme/app_theme.dart';

/// 测试环境默认用 Ahem 占位字体（全是方块）——预览图要「像真实界面」，
/// 所以把内置 MiSans 与 EtaIcons 字形都真正加载进 FontLoader。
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
  // 图标字体：Icon(EtaIcons.*) 的 fontFamily 是裸名 'EtaIcons'（见 eta_icons.dart），
  // 需按同一 family 注册，否则测试里只画出占位方块（真机由 pubspec 字体声明生效）。
  final iconLoader = FontLoader('EtaIcons')
    ..addFont(rootBundle.load('assets/fonts/EtaIcons.ttf').then((b) => b));
  await iconLoader.load();
}

void main() {
  testWidgets('renders the native library integrity status row (four-state preview)', (tester) async {
    await _loadFonts();

    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final outDir = Directory('build/integrity_preview');
    if (outDir.existsSync()) outDir.deleteSync(recursive: true);
    outDir.createSync(recursive: true);

    Future<void> shoot(
      String name,
      NativeIntegrityState state, {
      Brightness brightness = Brightness.dark,
    }) async {
      final key = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(
            brightness == Brightness.dark ? AppPalette.dark : AppPalette.light,
            brightness,
          ),
          home: Scaffold(
            body: Center(
              child: RepaintBoundary(
                key: key,
                child: SizedBox(
                  width: 520,
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: _PreviewCard(state: state),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(key),
      );
      final bytes = await tester.runAsync(() async {
        final img = await boundary.toImage(pixelRatio: 2.0);
        final data = await img.toByteData(format: ui.ImageByteFormat.png);
        img.dispose();
        return data;
      });
      final png = bytes!.buffer.asUint8List(
        bytes.offsetInBytes,
        bytes.lengthInBytes,
      );
      File('${outDir.path}/$name.png').writeAsBytesSync(png);
    }

    // 深色主题（默认）
    await shoot('signed', NativeIntegrityState.signed);
    await shoot('hash_only', NativeIntegrityState.hashOnly);
    await shoot('missing', NativeIntegrityState.missing);
    await shoot('tampered', NativeIntegrityState.tampered);
    // 浅色主题（对照：同一行小字在亮底上的可读性）
    await shoot(
      'light_missing',
      NativeIntegrityState.missing,
      brightness: Brightness.light,
    );

    expect(
      File('${outDir.path}/missing.png').existsSync(),
      isTrue,
      reason: 'the preview image must be written',
    );
  });
}

/// 复刻 security_section_view.dart 里 `_buildIntegrityNote` 的渲染：
/// 同一套 switch 分支 + 同一套 Padding/Row/Text 参数，方便肉眼比对。
class _PreviewCard extends StatelessWidget {
  const _PreviewCard({required this.state});

  final NativeIntegrityState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = scheme.onSurface.withValues(alpha: 0.5);
    final (IconData? icon, Color color, String text) = switch (state) {
      NativeIntegrityState.hashOnly => (
          EtaIcons.shieldOutline,
          muted,
          '原生库完整性校验：仅摘要（清单未附带签名）',
        ),
      NativeIntegrityState.missing => (
          EtaIcons.alertOutline,
          scheme.error,
          '原生库完整性校验未生效：安装包缺少完整性清单，建议重新安装',
        ),
      NativeIntegrityState.tampered => (
          EtaIcons.alertOutline,
          scheme.error,
          '原生库完整性校验未通过：清单签名无效，建议重新安装',
        ),
      NativeIntegrityState.signed ||
      NativeIntegrityState.unavailableDev => (null, muted, ''),
    };
    return SettingSection(
      title: '安全',
      note: '不可逆删除本机全部账号凭据与登录会话。',
      children: [
        SettingTile(
          icon: EtaIcons.serverOutline,
          title: '流媒体服务器凭据',
          subtitle: '2.1 KB · 3 台服务器 · 密码与访问令牌',
          trailing: const SizedBox(width: 20),
        ),
        SettingTile(
          icon: EtaIcons.userOutline,
          title: '第三方账号会话',
          subtitle: '48.2 KB · 网易云 / 酷狗',
          trailing: const SizedBox(width: 20),
        ),
        SettingTile(
          icon: EtaIcons.storageOutline,
          title: '本地用户库',
          subtitle: '12.0 KB · Subsonic 账号与收藏数据',
          trailing: const SizedBox(width: 20),
        ),
        if (icon != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, size: 14, color: color),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    text,
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.35,
                      color: color,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
