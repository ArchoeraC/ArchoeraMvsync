// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 系统关机 / 注销时的「即将退出」倒计时提示。
///
/// 定位：系统结束会话**不是用户主动关闭**，窗口突然消失会让人以为是崩溃；
/// 这里先浮出一条倒计时告知「马上要退出」，倒计时结束再由宿主继续走统一退出
/// （落盘 → `exit(0)` 已在倒计时之前完成）。
///
/// 刻意**不提供取消**：会话已经由系统在结束，应用无力阻止，给一个假的取消按钮
/// 只会误导。因此整块提示用 [IgnorePointer] 包住，不抢点击、不抢焦点。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

/// 倒计时提示条（纯展示 + 计时；可单测）。
class ShutdownCountdownBanner extends StatefulWidget {
  const ShutdownCountdownBanner({
    super.key,
    required this.seconds,
    required this.label,
    required this.onDone,
  });

  /// 倒计时总秒数（>0 才展示；0 表示不提示，立即回调 [onDone]）。
  final int seconds;

  /// 文案构造器：传入剩余秒数（宿主注入 l10n，便于单测不依赖本地化）。
  final String Function(int seconds) label;

  /// 倒计时结束（或 0 秒直接跳过）时回调；宿主据此收尾退出。
  final VoidCallback onDone;

  @override
  State<ShutdownCountdownBanner> createState() =>
      _ShutdownCountdownBannerState();
}

class _ShutdownCountdownBannerState extends State<ShutdownCountdownBanner> {
  late int _remaining = widget.seconds;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    if (_remaining <= 0) {
      // 0 秒：不展示；不能在 build 期回调宿主，排到当前帧之后。
      WidgetsBinding.instance.addPostFrameCallback((_) => widget.onDone());
      return;
    }
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() => _remaining -= 1);
      if (_remaining <= 0) {
        timer.cancel();
        widget.onDone();
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_remaining <= 0) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final total = widget.seconds > 0 ? widget.seconds : 1;
    final progress = (total - _remaining) / total;
    return IgnorePointer(
      child: SafeArea(
        minimum: const EdgeInsets.only(left: 16, right: 16, bottom: 32),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: Semantics(
            liveRegion: true,
            child: DecoratedBox(
              // 只用「稍亮的实心底 + 圆角」与页面区分：描边（hairline）加阴影在
              // 深色小胶囊上会在文字下方形成两条线（描边一条 + 阴影边缘一条），
              // 实测很扎眼，故一律不用。
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(
                        value: progress,
                        strokeWidth: 2,
                        color: scheme.primary,
                        backgroundColor: scheme.onSurface.withValues(
                          alpha: 0.12,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      widget.label(_remaining),
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
