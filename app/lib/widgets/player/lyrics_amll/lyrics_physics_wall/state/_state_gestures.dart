// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../lyrics_physics_wall.dart';

/// 用户交互：拖拽/滚轮浏览偏移、回弹定时器与点击 seek。
///
/// 只含私有实现，字段仍由 [_AmllPhysicsWallState] 持有（同一 library 可见）。
extension _WallGestureParts on _AmllPhysicsWallState {
  /// 把用户浏览偏移并入各行弹簧目标（无级联延迟）。
  ///
  /// [snap] 触摸拖拽时直接跟手（对齐 AMLL `ContinuousScroll` 的 `snapPosY`）；
  /// 滚轮走弹簧（`DiscreteScroll`）。只处理视口窗口内的行。
  void _pushUserTargets({bool snap = false}) {
    if (_c.centers.isEmpty || _y.isEmpty) return;
    // 用户浏览期间目标逐帧变化：暂停烘焙重建（回弹/静止后恢复）。
    _c.staticIdle = false;
    _c.userScrolling = _dragging;
    final anchor = (_anchorIdx >= 0 && _anchorIdx < _c.centers.length)
        ? _anchorIdx
        : 0;
    _updateWindow();
    _ensureMeasured(_winStart, _winEnd);
    final n = _y.length;
    for (var i = 0; i < n; i++) {
      final spring = _y[i];
      final to = _targetForUser(i, anchor);
      if (i < _winStart || i >= _winEnd) {
        spring.park(to);
      } else {
        spring.params = _posYParams;
        if (snap) {
          spring.hardSet(to);
        } else {
          spring.setTarget(to);
        }
      }
      _c.y[i] = spring.current;
    }
    _ensureTicker();
    _repaint.notify();
  }

  /// 手动浏览：重置 5s 无操作后回弹到当前行（对齐上游）。
  void _beginUserScroll() {
    // 用户接管滚动：立即交回逐行弹簧（刚性滚动只服务于自动跟随）。
    _finishGlide();
    _dragging = true;
    // 立即切换到「浏览态」外观（全行清晰、不按距离压暗），不等下一帧 tick。
    _c.userScrolling = true;
    _c.blurStrengthSettled = false;
    _userReset?.cancel();
  }

  void _armUserReset() {
    _userReset?.cancel();
    _userReset = Timer(const Duration(milliseconds: 5000), () {
      if (!mounted) return;
      _user = 0;
      _dragging = false;
      _c.userScrolling = false;
      // 不能在此时用 `_pushUserTargets`：它的锚点还是浏览开始前的 `_anchorIdx`，
      // 回弹会先落到旧行再跳新行。直接按当前播放位置重新取锚点。
      _maybeRetarget(force: true);
    });
  }

  void _seekAt(double y) {
    final n = _c.y.length;
    if (n == 0) return;
    var best = 0;
    var bd = double.infinity;
    for (var i = 0; i < n; i++) {
      final d = (y - _c.y[i]).abs();
      if (d < bd) {
        bd = d;
        best = i;
      }
    }
    // 点击即退出“用户浏览态”：清偏移/停 5s 回弹定时器，
    // 让随后的位置推进（seek）正常驱动动效与高亮。
    _userReset?.cancel();
    _user = 0;
    _dragging = false;
    _pushUserTargets();
    widget.onSeek(_c.groups[best].original.timeMs);
  }
}
