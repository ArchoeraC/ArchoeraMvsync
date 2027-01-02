# MCP 接入（本地控制服务）
> 目标：让 MCP 客户端（Claude Desktop / Codex / Cursor / 自研 Agent 等）与本机播放器交互——查询播放状态、控制播放与队列、搜索在线音源与本地曲库、切换主题、收藏、播放历史、只读应用偏好。

本服务**默认关闭**，不改变「单进程、无侧车」的既有形态；它是一个**事件驱动**的本地 HTTP 监听（`dart:io` 事件循环，无轮询、无定时拉取），默认仅绑定 `127.0.0.1`，普通用户即可运行（非特权端口，无需管理员权限）。代码位置：`app/lib/services/mcp/`（协议/动作/传输），偏好 `app/lib/stores/prefs_mcp.dart`，设置页 `settings_sections_mcp.dart`。

## 1. 开启与配置
设置 → **MCP 接入**：**启用 MCP 控制**（总开关，默认关；关闭即停止监听）；**监听端口**（1024~65535，默认 `14559`，修改后自动重启监听）；**访问密钥**（128-bit 十六进制，首次开启自动生成，可复制 / 重新生成）；**允许免密钥访问**（默认关，开启后本机任意程序可直接访问，不推荐）；**允许局域网访问**（默认关，开启绑定 `0.0.0.0`，需弹窗确认，局域网内其它设备可连接但仍要求密钥）；**能力开关**（11 组能力独立控制，**默认全关**，未开启的能力不出现在工具列表 / 路由中）。

> 变更端口 / 密钥 / 局域网 / 能力组会即时重启监听（幂等）。

## 2. 事件驱动与资源占用
- 传输层是 `dart:io` `HttpServer`（平台事件循环，epoll/kqueue），**空闲时不占用 CPU**：没有请求就没有回调，不存在轮询线程或定时拉取。
- 播放状态推送（WebSocket）**由状态变化事件触发**，进度通知在推送路径上做时间节流（同一秒内合并），不额外起 Timer；只有总开关开启后才绑定端口，关闭即释放监听与全部 WebSocket 连接。

## 3. 三种协议入口
全部为**标准格式**，不照搬任何第三方自定义封装：

| 入口 | 路径 | 协议 |
|---|---|---|
| MCP | `http://<host>:<port>/mcp` | Model Context Protocol（Streamable HTTP，JSON-RPC 2.0） |
| REST | `http://<host>:<port>/api` | HTTP + JSON（标准方法/状态码语义） |
| WebSocket | `ws://<host>:<port>/ws` | JSON-RPC 2.0（双向：请求-响应 + 服务端通知） |

`<host>` 默认 `127.0.0.1`；开启局域网访问后可用本机局域网 IP（设置页显示）。鉴权：请求头 `X-Archoera-Key: <key>`，或 `Authorization: Bearer <key>`。`/` 与 `/api/health` 免鉴权（仅返回无敏感信息的存活性/入口信息）。`Origin` 校验拒绝非本机来源（DNS rebinding 防护）。
### 3.1 MCP
- 传输：Streamable HTTP。`POST /mcp` 发送 JSON-RPC 消息；响应 `Content-Type: application/json`（不启用 SSE）。
- 握手：首个 `POST /mcp` 必须是 `initialize`；响应头返回 `Mcp-Session-Id`，之后所有请求携带该头。`GET /mcp` 返回 `405`（不提供 SSE 流）；`DELETE /mcp` 关闭会话。版本协商：回显客户端请求的受支持版本，否则回退 `2025-11-25`（受支持集合见 `mcp_protocol.dart` 的 `kMcpSupportedVersions`）；`MCP-Protocol-Version` 头不受支持时返回 `400`。
- 方法：`initialize`、`notifications/initialized`、`ping`、`tools/list`、`tools/call`、`resources/list`、`resources/read`、`prompts/list`；资源：`archoera://now-playing`、`archoera://queue`、`archoera://library/summary`。会话上限 8 个、空闲 30 分钟回收（有界内存）。

客户端配置示例（直接填写远程 URL 的客户端）：

```json
{
  "mcpServers": {
    "archoera-mvsync": {
      "type": "http",
      "url": "http://127.0.0.1:14559/mcp",
      "headers": { "X-Archoera-Key": "<设置页显示的访问密钥>" }
    }
  }
}
```

调试：`npx @modelcontextprotocol/inspector` 选择 Streamable HTTP，填入上述 URL。
### 3.2 REST
响应：成功 `200` + JSON；错误为 `4xx/5xx` + `{"error":{"code","message"}}`。`code` 取值：`invalid_argument`(400) / `not_found`(404) / `unsupported`(403) / `unavailable`(503)。

- **读**：`GET /api/health`（存活性，免鉴权）、`GET /api/info`（版本、端口、局域网标志、端点、已启用能力）、`GET /api/status`（播放状态）、`GET /api/player`（同 status）、`GET /api/now-playing`（当前曲目与进度）、`GET /api/queue`（队列与模式）、`GET /api/preferences?keys=a,b`（偏好只读，敏感键剔除）、`GET /api/tools`（已启用工具目录，JSON Schema）、`GET /api/search?source=&q=&limit=&page=`（在线搜索）、`GET /api/library/search?q=&limit=&offset=`、`GET /api/library/random?limit=`、`GET /api/library/stats`。
- **写**：`POST /api/tools/{name}`（通用调用，JSON 体即工具参数，覆盖全部工具）、`POST /api/player/play|pause|toggle|stop|next|previous`、`POST /api/player/seek`（`{ "positionMs": 0 }`）、`PUT /api/player/volume`（`{ "volume": 0.5 }`）、`PUT /api/player/repeat`（`{ "mode": "off|list|one" }`）、`PUT /api/player/shuffle`（`{ "enabled": true }`）、`PUT /api/player/quality`（`{ "quality": "hq" }`）、`POST /api/player/track`（`{ "ref": "netease:123" }`，或 `track`/`source`+`id`）、`POST /api/player/tracks`（`{ "tracks": [...], "startIndex": 0 }`）、`POST /api/queue/play`（`{ "index": 0 }`）、`POST /api/queue/add`（`{ "tracks": [...], "position": "next|end" }`）、`PUT /api/queue/tracks/move`（`{ "from": 0, "to": 2 }`）、`DELETE /api/queue/tracks/{index}`（移除队列项）、`DELETE /api/queue`（清空队列）。

其余工具（主题 / 收藏 / 历史 / 睡眠定时等）统一走 `POST /api/tools/{name}`。
### 3.3 WebSocket
连接后服务端推送 `server.hello`；客户端以 JSON-RPC 2.0 发送请求（`{"jsonrpc":"2.0","id":1,"method":"get_status","params":{}}`），服务端回 `{"jsonrpc":"2.0","id":1,"result":{...}}`，并在播放状态变化时主动推送通知：`player.state`（播放/曲目/队列/模式变化）、`player.position`（进度，同一秒内合并节流）。

## 4. 工具（能力组 → 工具）
工具名同时作为 MCP 工具名、REST `/api/tools/{name}` 与 WebSocket 方法名。

- `read`：`get_status`、`get_now_playing`、`get_queue`、`get_info`、`list_sources`
- `playback`：`play`、`pause`、`toggle`、`stop`、`next_track`、`previous_track`、`seek`、`set_volume`、`set_repeat_mode`、`set_shuffle`、`set_quality`、`play_track`、`play_tracks`、`set_sleep_timer`、`cancel_sleep_timer`
- `queue`：`queue_add`、`queue_play_index`、`queue_remove`、`queue_move`、`queue_clear` ｜ `search`：`search_online`、`search_all` ｜ `library`：`library_search`、`library_random`、`library_stats`
- `preferences`：`get_preferences` ｜ `appearance`：`set_theme_mode` ｜ `collection`：`get_like_status`、`like_track`、`unlike_track`、`list_liked` ｜ `history`：`history_list`、`history_clear` ｜ `lyrics`：`get_lyrics`

**曲目引用**：搜索 / 曲库 / 历史结果都带稳定 `ref`（`source:id`），`play_track` / `play_tracks` / `queue_add` / 收藏类工具优先用 `ref`（服务端有界缓存命中），也接受完整 `track` 对象或 `source` + `id`。

## 5. 安全
- 默认仅绑定回环 `127.0.0.1`；局域网访问默认关，开启需弹窗确认且仍要求密钥。默认要求访问密钥；密钥恒定时间比较。**SEC-10**：密钥权威存储改为**凭据保险库**（vault，uid `mcp:accessKey`，AES 加密落盘），`prefs.json` 不再写明文（旧值一次性迁移并清除）。
- **信任边界（SEC-10）**：访问密钥用于**隔离浏览器 / 跨源与无凭据调用方**——局域网模式下传输为**明文 HTTP（无 TLS）**，密钥 / 搜索词 / 播放内容可被同网段嗅探；密钥虽已加密落盘，但 **crypto 模式的主密钥存于 OS 安全存储 / file 后端**（同用户进程可读），故**同用户的恶意本地进程在 crypto 模式下仍可能取得密钥**。故本服务定位是「本机可信环境下的可选控制接口」，不构成对同机恶意进程或嗅探的防护。
- `Origin` 校验（缺省允许 = 原生客户端；存在时仅允许 localhost/127.0.0.1/::1）；能力组默认全关；关闭总开关即停止监听；偏好只读接口剔除敏感键（含 key/secret/token/password/cookie/credential）；不写系统目录、不注册服务、不请求提权。

> 与 `docs/architecture.md` §9「桌面端零 TCP 端口」的关系：本服务是对该原则的**显式可选例外**——默认不监听，只有用户主动开启后才有回环监听（可选手动放开到局域网），且不改变播放链路的进程内 FFI 直连形态。

## 6. 实现说明
- 纯 Dart（`dart:io` `HttpServer` / `WebSocketTransformer`），无新增依赖，三平台一致；不调用任何平台 API，符合「系统调用统一走 C++ 桥接器」边界。动作层 `McpActions` 是唯一事实源：MCP / REST / WebSocket 三入口共用同一工具目录与处理函数，避免协议实现漂移；有界曲目缓存（默认 500 条，LRU）供跨请求的 `ref` 引用。
- 单测：`app/test/mcp_protocol_test.dart`（配置值语义、恒定时间比较、缓存、MCP 握手/会话/工具列举与调用、工具目录完整性）、`app/test/mcp_http_test.dart`（真实回环 HTTP：鉴权 / Origin / REST / MCP 往返）。
