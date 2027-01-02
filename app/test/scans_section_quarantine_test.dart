// ArchoeraMvsync UI
// SPDX-License-Identifier: AGPL-3.0-or-later

// 回归：隔离区列表首次无记录时（quarantine 目录不存在）应正常显示「空」，
// 不因 const 列表 sort 异常卡在加载态（Cannot modify an unmodifiable list）。

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/l10n/generated/app_localizations.dart';
import 'package:archoera_mvsync/settings/scans_section.dart';
import 'package:archoera_mvsync/stores/app_prefs.dart';

class _NoSideEffectPrefs extends AppPrefsNotifier {
  @override
  AppPrefs build() => AppPrefs();
}

void main() {
  testWidgets('quarantine: renders empty without a quarantine directory and does not get stuck loading', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appPrefsProvider.overrideWith(_NoSideEffectPrefs.new)],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(
            body: SingleChildScrollView(child: ScansSection()),
          ),
        ),
      ),
    );
    // 等 initState 的 _refreshQuarantine 异步收敛
    await tester.pumpAndSettle();

    // 无隔离目录时应结束加载态，不残留无限转圈
    expect(
      find.byType(LinearProgressIndicator),
      findsNothing,
      reason: 'without a quarantine directory the loading state ends and no spinner remains',
    );
    // 空状态文案（测试默认 en locale）
    expect(
      find.text('No quarantined files'),
      findsOneWidget,
      reason: 'shows the quarantine empty state instead of loading forever',
    );
  });
}
