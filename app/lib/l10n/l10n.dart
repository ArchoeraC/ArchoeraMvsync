// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 国际化接入层：locale 解析 + 非 Widget 层文案访问 + context 扩展。
library;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/security/vault_process.dart' show VaultErrorReason, VaultException;
import '../stores/app_prefs.dart';
import 'generated/app_localizations.dart';

/// 当前生效 Locale：设置的语言优先，否则跟随系统。
final localeProvider = Provider<Locale>((ref) {
  final code = ref.watch(appPrefsProvider).locale;
  if (code != null && code.isNotEmpty) {
    final parts = code.split('-');
    return Locale(parts.first, parts.length > 1 ? parts[1] : null);
  }
  // 跟随系统
  return PlatformDispatcher.instance.locale;
});

/// 系统 locale（`zh_CN` / `en-US` 归一成 [Locale]）。
Locale systemLocale() {
  final raw = PlatformDispatcher.instance.locale.toLanguageTag();
  final parts = raw.replaceAll('-', '_').split('_');
  return parts.length >= 2 ? Locale(parts[0], parts[1]) : Locale(parts[0]);
}

/// 非 Widget 层（API / 服务 / 通知）读取当前文案。
///
/// 设置里的界面语言写进 `appPrefsProvider`，但 API 层没有 Container：
/// [l10nRef] 由应用启动时注入（`ref.read(l10nProvider)`），这样错误提示
/// 也能跟随用户选择的语言；测试或无启动注入时回退系统 locale。
AppLocalizations Function()? l10nRef;

/// 当前界面文案（非 Widget 层用）：优先启动注入的 provider，回退系统语言。
AppLocalizations currentL10n() =>
    l10nRef?.call() ?? lookupAppLocalizations(systemLocale());

/// 注入处：启动时把 provider 的读取接上（见 `startup_phases.dart`）。
void bindL10n(WidgetRef ref) {
  l10nRef = () => ref.read(l10nProvider);
}

/// 当前语言的本地化文案（无 BuildContext 场景：controller / notifier）。
final l10nProvider = Provider<AppLocalizations>(
  (ref) => lookupAppLocalizations(ref.watch(localeProvider)),
);

/// `context.l10n` 便捷访问（Widget 层）。
extension AppLocalizationsContext on BuildContext {
  AppLocalizations get l10n => AppLocalizations.of(this);
}

/// 本地化音质标签。
String l10nQualityLabel(AppLocalizations l10n, String quality) {
  switch (quality) {
    case 'lossless':
      // 与 Hi-Res / HQ / SQ / LQ 保持一致：音质档位标签统一用英文术语。
      return 'Lossless';
    case 'hi-res':
      return 'Hi-Res';
    case 'hq':
      return 'HQ';
    case 'sq':
      return 'SQ';
    case 'lq':
      return 'LQ';
    default:
      return quality;
  }
}

/// 本地化播放模式标签。
String l10nRepeatModeLabel(AppLocalizations l10n, String mode) {
  switch (mode) {
    case 'off':
      return l10n.repeatModeOff;
    case 'list':
      return l10n.repeatModeList;
    case 'one':
      return l10n.repeatModeOne;
    default:
      return mode;
  }
}

/// 凭据保险库错误 → 用户可读文案（按结构化原因映射，不直接展示
/// [VaultException.message] 里的中文技术信息）。
String vaultErrorText(AppLocalizations l10n, VaultException e) {
  switch (e.reason) {
    case VaultErrorReason.notFound:
      return l10n.vaultErrNotFound;
    case VaultErrorReason.unavailable:
      return l10n.vaultErrUnavailable;
    case VaultErrorReason.processStartTimeout:
      return l10n.vaultErrStartTimeout;
    case VaultErrorReason.processStartFailed:
      return l10n.vaultErrStartFailed;
    case VaultErrorReason.processCommTimeout:
      return l10n.vaultErrCommTimeout;
    case VaultErrorReason.processCommFailed:
      return l10n.vaultErrCommFailed;
    case VaultErrorReason.handshakeFailed:
      return l10n.vaultErrHandshake;
    case VaultErrorReason.passwordRequired:
      return l10n.vaultErrPasswordRequired;
    case VaultErrorReason.passwordOrRecoveryRequired:
      return l10n.vaultErrRecoveryRequired;
    case VaultErrorReason.anchorInvalid:
      return l10n.vaultErrAnchorInvalid;
    case VaultErrorReason.anchorMismatch:
      return l10n.vaultErrAnchorMismatch;
    case VaultErrorReason.processExited:
      return l10n.vaultErrProcessExited;
    case VaultErrorReason.selfVerifyFailed:
      return l10n.vaultErrSelfVerify;
    case VaultErrorReason.initResponseInvalid:
      return l10n.vaultErrInitResponse;
    case VaultErrorReason.unknown:
    case null:
      return l10n.vaultErrGeneric;
  }
}
