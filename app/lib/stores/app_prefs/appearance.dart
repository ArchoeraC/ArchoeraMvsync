// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../app_prefs.dart';

mixin _AppPrefsAppearanceActions on Notifier<AppPrefs> {
  /// 设置封面切换动效样式（scale / slide / fade）。
  void setTransitionStyle(String value) {
    state = state.copyWithTransitionStyle(value);
    state.save();
  }

  /// 设置播放页背景样式（gradient / blur / solid / ripple / fluid / titanium）、
  /// 水纹速度（1~6）、流体参数（流速 0.1~10 / 渲染比例 0.5~2 / 帧率 24~120 /
  /// 暂停冻结 / 节拍脉动）与流沙参数（取色算法 / 颗粒 / 闪粉 / 高光 / 金属化 /
  /// 锋线迁移时长 / 抖动）。
  void setPlayerBackground({
    String? type,
    double? rippleSpeed,
    double? flowSpeed,
    double? renderScale,
    int? fps,
    bool? freezeOnPause,
    bool? beat,
    String? titaniumPaletteAlgorithm,
    double? titaniumGrain,
    double? titaniumSparkle,
    double? titaniumSheen,
    double? titaniumMetalness,
    int? titaniumCrestShiftMs,
    bool? titaniumDithering,
    double? dim,
    double? blurRadius,
    double? saturation,
    double? coverToneContrast,
    String? hybridEffect,
    double? hybridOpacity,
    int? fadeMs,
    String? fadeCurve,
    String? fluidRenderer,
    String? scrimPreset,
    String? coverStyle,
  }) {
    state = state.copyWithPlayerBackground(
      type: type,
      rippleSpeed: rippleSpeed,
      flowSpeed: flowSpeed,
      renderScale: renderScale,
      fps: fps,
      freezeOnPause: freezeOnPause,
      beat: beat,
      titaniumPaletteAlgorithm: titaniumPaletteAlgorithm,
      titaniumGrain: titaniumGrain,
      titaniumSparkle: titaniumSparkle,
      titaniumSheen: titaniumSheen,
      titaniumMetalness: titaniumMetalness,
      titaniumCrestShiftMs: titaniumCrestShiftMs,
      titaniumDithering: titaniumDithering,
      dim: dim,
      blurRadius: blurRadius,
      saturation: saturation,
      coverToneContrast: coverToneContrast,
      hybridEffect: hybridEffect,
      hybridOpacity: hybridOpacity,
      fadeMs: fadeMs,
      fadeCurve: fadeCurve,
      fluidRenderer: fluidRenderer,
      scrimPreset: scrimPreset,
      coverStyle: coverStyle,
    );
    state.save();
  }

  /// 设置自适应画质（按帧时间自动调整水纹渲染分辨率；默认关）。
  void setAdaptiveRenderQuality(bool value) {
    state = state.copyWithAdaptiveRenderQuality(value);
    state.save();
  }

  /// 设置进度条 / 播放条细节（悬停提示 / 进度歌词 / 吸附 / 时间格式 / 来源 /
  /// 播放条进度样式）。
  void setProgressDisplay({
    bool? showTooltip,
    bool? showLyric,
    bool? snapToLyric,
    String? timeFormat,
    bool? showSource,
    String? barProgressStyle,
  }) {
    state = state.copyWithProgressDisplay(
      showTooltip: showTooltip,
      showLyric: showLyric,
      snapToLyric: snapToLyric,
      timeFormat: timeFormat,
      showSource: showSource,
      barProgressStyle: barProgressStyle,
    );
    state.save();
  }

  /// 设置播放页封面布局（布局 / 占比 / 自动居中 / 跟随封面色）。
  void setCoverLayout({
    String? layout,
    double? ratio,
    bool? autoCenter,
    bool? followCoverColor,
  }) {
    state = state.copyWithCoverLayout(
      layout: layout,
      ratio: ratio,
      autoCenter: autoCenter,
      followCoverColor: followCoverColor,
    );
    state.save();
  }

  /// 设置自动沉浸（默认关）。
  void setAutoImmersive(bool value) {
    state = state.copyWithAutoImmersive(value);
    state.save();
  }

  /// 设置「性能 / 渲染」开关：水纹 GPU 着色器 / 动态层降分辨率 / 损伤区裁剪。
  /// 后两者仅 CPU 网格回退路径生效（见 [RenderPrefs]）。
  void setRippleRender({bool? shader, bool? lowRes, bool? damageClip}) {
    state = state.copyWithRippleRender(
      shader: shader,
      lowRes: lowRes,
      damageClip: damageClip,
    );
    state.save();
  }

  /// 设置歌词区上下渐隐实现（`wall` / `shader` / `off`）。
  void setLyricsEdgeFade(String value) {
    state = state.copyWithLyricsEdgeFade(value);
    state.save();
  }

  /// 设置渲染帧数上限（30~165 FPS；越界值收敛）。
  void setRenderFps(int fps) {
    state = state.copyWithRenderFps(fps);
    state.save();
  }

  /// 设置 macOS 显卡选择（`auto` / `discrete` / `integrated`；**重启后生效**：
  /// 引擎启动时就要选设备）。
  void setMacosGPU(String value) {
    state = state.copyWithMacosGPU(value);
    state.save();
  }

  /// 设置自定义主色（null = 恢复默认亮蓝）。
  void setAccent(int? accent) {
    state = state.copyWithAccent(accent);
    state.save();
  }

  /// 设置主题色来源（default/custom/cover/solid）。
  void setThemeSource(String value) {
    state = state.copyWithThemeSource(value);
    state.save();
  }

  /// 设置全局着色开关。
  void setGlobalTint(bool value) {
    state = state.copyWithGlobalTint(value);
    state.save();
  }

  /// 设置外观风格（solid/image）。
  void setAppearanceStyle(String value) {
    state = state.copyWithAppearanceStyle(value);
    state.save();
  }

  /// 设置页面切换动效（none/fade/slide/zoom）。
  void setRouteTransition(String value) {
    state = state.copyWithRouteTransition(value);
    state.save();
  }

  /// 设置侧边栏（折叠状态 / 导航高亮动效）。
  void setSidebar({bool? collapsed, String? navStyle}) {
    state = state.copyWithSidebar(collapsed: collapsed, navStyle: navStyle);
    state.save();
  }

  /// 设置侧边栏自定义（导航项显示顺序 / 隐藏项集合）。
  void setSidebarCustomize({List<String>? order, Set<String>? hidden}) {
    state = state.copyWithSidebarCustomize(order: order, hidden: hidden);
    state.save();
  }

  /// 设置界面语言（null = 跟随系统）。
  void setLocale(String? code) {
    state = state.copyWithLocale(code);
    state.save();
  }

  /// 设置播放条悬浮模式。
  void setFloatingPlayerBar(bool value) {
    state = state.copyWithFloatingBar(value);
    state.save();
  }

  /// 记录窗口几何（退出时调用；下次启动恢复）。
  void setWindowGeometry({
    required int width,
    required int height,
    int? x,
    int? y,
  }) {
    state = state.copyWithWindowGeometry(
      width: width,
      height: height,
      x: x,
      y: y,
    );
    state.save();
  }

  /// 设置窗口装饰方案（system / caption / borderless）。
  void setWindowDecor(String value) {
    state = state.copyWithWindowDecor(value);
    state.save();
  }

  /// 无边框方案下自动隐藏窗口按钮（默认关，触摸屏用户需要保持可点击）。
  void setAutoHideWindowControls(bool value) {
    state = state.copyWithAutoHideWindowControls(value);
    state.save();
  }

  /// 设置主题模式（light/dark/system）。
  void setThemeMode(String value) {
    state = state.copyWithThemeMode(value);
    state.save();
  }

  /// 设置封面圆角（0~16px）。
  void setCoverRadius(double value) {
    state = state.copyWithAppearance(coverRadius: value);
    state.save();
  }

  void setOledBlack(bool value) {
    state = state.copyWithThemeExtras(oledBlack: value);
    state.save();
  }

  void setHighContrast(bool value) {
    state = state.copyWithThemeExtras(highContrast: value);
    state.save();
  }

  void setWindowMaterial(String value) {
    state = state.copyWithThemeExtras(windowMaterial: value);
    state.save();
  }

  void setUiDensity(String value) {
    state = state.copyWithThemeExtras(uiDensity: value);
    state.save();
  }

  void setUiRadiusScale(double value) {
    state = state.copyWithThemeExtras(uiRadiusScale: value);
    state.save();
  }

  void setAppearancePresetData(Map<String, dynamic> data) {
    state = AppPrefs(initialData: data);
    state.save();
  }

  void setCustomAppearancePresets(List<Map<String, dynamic>> presets) {
    state = state.copyWithCustomAppearancePresets(presets);
    state.save();
  }

  /// 设置顶栏微型天气组件开关（默认关；开启后才可能发起定位/天气请求）。
  void setWeatherEnabled(bool value) {
    state = state.copyWithWeather(enabled: value);
    state.save();
  }

  /// 设置天气「自动定位」（按 IP；默认关，隐私优先）。
  void setWeatherAutoLocate(bool value) {
    state = state.copyWithWeather(autoLocate: value);
    state.save();
  }

  /// 设置手动城市（null = 清除；填写后不再进行 IP 定位）。
  void setWeatherCity(String? city) {
    state = state.copyWithWeather(city: city);
    state.save();
  }

  /// 设置自动定位来源（`ip` 按出口 IP / `system` 系统定位优先，
  /// 失败自动回退 IP；非法值不写入）。
  void setWeatherLocateSource(String value) {
    state = state.copyWithWeather(locateSource: value);
    state.save();
  }
}
