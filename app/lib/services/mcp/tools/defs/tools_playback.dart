// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../mcp_tools.dart';

List<McpTool> _readOnlyTools(McpActions api) => [
  // ── 只读 ──────────────────────────────────────────────────────
  McpTool(
    name: 'get_status',
    title: '获取播放状态',
    description: '返回当前播放状态：播放/缓冲、进度、时长、音量、播放模式、音质与当前曲目。',
    capability: McpCapability.read,
    readOnly: true,
    inputSchema: _schema(const {}),
    handle: (args) async => api.status(),
  ),
  McpTool(
    name: 'get_now_playing',
    title: '获取当前曲目',
    description: '返回当前正在播放（或暂停）的曲目摘要与进度。',
    capability: McpCapability.read,
    readOnly: true,
    inputSchema: _schema(const {}),
    handle: (args) async => api.nowPlaying(),
  ),
  McpTool(
    name: 'get_queue',
    title: '获取播放队列',
    description: '返回当前播放队列（含索引、是否当前曲目）与循环/随机模式。',
    capability: McpCapability.read,
    readOnly: true,
    inputSchema: _schema(const {}),
    handle: (args) async => api.queueStatus(),
  ),
  McpTool(
    name: 'get_info',
    title: '获取服务信息',
    description: '返回应用名称、版本与运行平台。',
    capability: McpCapability.read,
    readOnly: true,
    inputSchema: _schema(const {}),
    handle: (args) async => api.appInfo(),
  ),
  McpTool(
    name: 'list_sources',
    title: '列出可用音源',
    description: '列出当前已启用且可搜索的在线音源及其登录状态。',
    capability: McpCapability.read,
    readOnly: true,
    inputSchema: _schema(const {}),
    handle: (args) async => {'sources': api.listSources()},
  ),
];

List<McpTool> _playbackControlTools(McpActions api) => [
  // ── 播放控制 ──────────────────────────────────────────────────
  McpTool(
    name: 'play',
    title: '播放',
    description: '开始或继续播放（已在播放时不重复操作）。',
    capability: McpCapability.playback,
    idempotent: true,
    inputSchema: _schema(const {}),
    handle: (args) => api.play(),
  ),
  McpTool(
    name: 'pause',
    title: '暂停',
    description: '暂停播放（已暂停时不重复操作）。',
    capability: McpCapability.playback,
    idempotent: true,
    inputSchema: _schema(const {}),
    handle: (args) => api.pause(),
  ),
  McpTool(
    name: 'toggle',
    title: '播放/暂停切换',
    description: '在播放与暂停之间切换。',
    capability: McpCapability.playback,
    idempotent: false,
    inputSchema: _schema(const {}),
    handle: (args) => api.toggle(),
  ),
  McpTool(
    name: 'stop',
    title: '停止',
    description: '停止播放并清空当前播放态。',
    capability: McpCapability.playback,
    idempotent: true,
    inputSchema: _schema(const {}),
    handle: (args) => api.stop(),
  ),
  McpTool(
    name: 'next_track',
    title: '下一首',
    description: '切换到队列中的下一首。',
    capability: McpCapability.playback,
    idempotent: false,
    inputSchema: _schema(const {}),
    handle: (args) => api.nextTrack(),
  ),
  McpTool(
    name: 'previous_track',
    title: '上一首',
    description: '切换到队列中的上一首。',
    capability: McpCapability.playback,
    idempotent: false,
    inputSchema: _schema(const {}),
    handle: (args) => api.previousTrack(),
  ),
  McpTool(
    name: 'seek',
    title: '跳转播放位置',
    description: '将当前曲目跳转到指定毫秒位置。',
    capability: McpCapability.playback,
    inputSchema: _schema(
      {'positionMs': _intProp('目标位置（毫秒）', min: 0)},
      required: ['positionMs'],
    ),
    handle: (args) => api.seek(_optInt(args, 'positionMs', min: 0)),
  ),
  McpTool(
    name: 'set_volume',
    title: '设置音量',
    description: '设置播放音量（0~1）。',
    capability: McpCapability.playback,
    inputSchema: _schema(
      {'volume': _numberProp('音量（0~1）', min: 0, max: 1)},
      required: ['volume'],
    ),
    handle: (args) => api.setVolume(_reqDouble(args, 'volume', min: 0, max: 1)),
  ),
  McpTool(
    name: 'set_repeat_mode',
    title: '设置循环模式',
    description: '设置循环模式：off 顺序播放 / list 列表循环 / one 单曲循环。',
    capability: McpCapability.playback,
    inputSchema: _schema(
      {'mode': _enumProp('循环模式', repeatModeCycle)},
      required: ['mode'],
    ),
    handle: (args) async => api.setRepeatMode(_reqString(args, 'mode')),
  ),
  McpTool(
    name: 'set_shuffle',
    title: '设置随机播放',
    description: '开启或关闭随机播放。',
    capability: McpCapability.playback,
    inputSchema: _schema(
      {'enabled': _boolProp('是否开启随机播放')},
      required: ['enabled'],
    ),
    handle: (args) async => api.setShuffle(_reqBool(args, 'enabled')),
  ),
  McpTool(
    name: 'set_quality',
    title: '设置音质',
    description: '切换当前音质档位（lq/sq/hq/lossless/hi-res）。',
    capability: McpCapability.playback,
    inputSchema: _schema(
      {'quality': _enumProp('音质档位', audioQualityLevels)},
      required: ['quality'],
    ),
    handle: (args) => api.setQuality(_reqString(args, 'quality')),
  ),
];

List<McpTool> _sleepTimerTools(McpActions api) => [
  // ── 睡眠定时 ──────────────────────────────────────────────────
  McpTool(
    name: 'set_sleep_timer',
    title: '设置睡眠定时',
    description: '设置倒计时分钟数暂停播放，或用 endOfTrack 在当前曲播完后暂停。',
    capability: McpCapability.playback,
    inputSchema: _schema({
      'minutes': _intProp('倒计时分钟数（>0）', min: 1, max: 600),
      'endOfTrack': _boolProp('播完当前曲后暂停'),
    }),
    handle: (args) async => api.setSleepTimer(
      minutes: _optInt(args, 'minutes', min: 1, max: 600),
      endOfTrack: _optBool(args, 'endOfTrack') ?? false,
    ),
  ),
  McpTool(
    name: 'cancel_sleep_timer',
    title: '取消睡眠定时',
    description: '取消当前睡眠定时。',
    capability: McpCapability.playback,
    inputSchema: _schema(const {}),
    handle: (args) async => api.cancelSleepTimer(),
  ),
];

List<McpTool> _lyricsTools(McpActions api) => [
  // ── 歌词 ─────────────────────────────────────────────────────
  McpTool(
    name: 'get_lyrics',
    title: '当前歌词',
    description: '返回当前曲目的歌词行（时间轴有序；无歌词为空数组）。',
    capability: McpCapability.lyrics,
    readOnly: true,
    inputSchema: _schema(const {}),
    handle: (args) async => api.lyrics(),
  ),
];
