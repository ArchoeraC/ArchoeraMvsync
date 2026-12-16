# 酷我（KW）音源协议说明

本文记录 ArchoeraMvsync 内置酷我音源**已落地**的协议事实与踩坑点，供后续维护
与排障对照。代码入口：

| 层 | 位置 | 职责 |
|---|---|---|
| 协议 | `app/lib/apis/kuwo/` | 纯函数 / 原始条目（DES、GBK、单引号 JSON、歌词载荷） |
| 门面 | `app/lib/services/kuwo/` | 归一为 `Track` / `CoverItem`、播放降级、会话落盘 |
| 注册 | `app/lib/services/source/platforms/kuwo_source.dart`、`lyrics/sources/kuwo_lyric_source.dart`、`widgets/dialogs/comment_platform.dart` | 音源 / 歌词 / 评论注册表 |
| 下载 | `app/lib/services/downloader/download_platform.dart` | `retry_with_url` 注入直链（Rust 侧无解析器） |

## 1. 参数加密（DES）

```
q = Base64( DES_ECB( ZeroPad(明文, 8), key[0..7] ) )
```

- 密钥只取字符串**前 8 字节**，不做哈希（客户端 `0x10119eb0`）；不足 8 字节补 0。
- 三把密钥：

  | 用途 | 原串 | 有效密钥 |
  |---|---|---|
  | 登录参数 | `kw@#d09b` | `kw@#d09b` |
  | 取流参数 | `MUSIC.*#$2016` | `MUSIC.*#` |
  | 虚拟用户关联 | `imbadboy@!153` | `imbadboy` |

- **判据**：必须对 Go `crypto/des` / OpenSSL `-des-ecb` 的已知答案，不能只跟
  自己比。2026-12-15 曾出现「三个向量自洽」但实现错的 bug：PC-1 只映射 56 位，
  却按 64 位装载子密钥（`_subKeys` 写满 `Uint8List(64)`），16 轮全错。
  修正后 `_subKeys` 只写前 56 位，`test/kuwo_crypto_test.dart` 用 Go 向量锚住。

## 2. 取流（`mobi.s`）

账号链路（PC 协议）：

```
http://nmobi.kuwo.cn/mobi.s
  ?type=convert_url_with_sign&br=<码率>&rid=<rid>&f=pc&from=PC
  &q=<DES 密文>
```

- 查询串里**必须**带 `type` / `br` / `rid`：
  - 只有 `f=…&q=…` → **404（空 body）**；
  - 有 `type` 但缺 `br` / `rid` → `{"code":4011,"msg":"parameter error"}`。
- 明文模板带 `loginUid` / `loginSid` / `token` / `timestamp` / `prod`；
  未登录时多数曲目照样能拿到真实码率（实测 Hi-Res `bitrate=2000, format=flac`）。
- 响应是**嵌在 JSON 里的 JSON**：外层 `data` 可能是指向内层对象的字符串，
  `kwParseAudioInfo` 两层都认。

免登录链路（车载端 / 网页协议，明文参数）：
`https://mobi.kuwo.cn/mobi.s?f=web&source=kwplayercar_…&from=PC&type=convert_url_with_sign&br=…&rid=…&user=…`
——会降级（Hi-Res → 48k AAC），个别曲目回 `bitrate=1 / duration=11`。

**校验**（`kwParseAudioInfo`）：

- `data.rid` 与请求不符 → 拒收（否则就是「点 A 播 B」）；
- `bitrate < 2` → 拒收（占位流播放器放不出声）；
- 档位按**实际** `bitrate`/`format` 反推，不信任请求档位。

门面策略：账号链路给出非占位结果即采信；该档无权益或链路报错才落免登录链路。

## 3. 旧版接口

| 接口 | 地址 | 特点 |
|---|---|---|
| 搜索 / 专辑 / 歌手 / 歌单 / 专辑详情 / 歌手曲目 | `search.kuwo.cn/r.s` | `'单引号'` JSON，`pn` 从 **0** 起 |
| 歌单详情 | `nplserver.kuwo.cn/pl.svc` | 标准 JSON |
| 榜单歌曲 | `kbangserver.kuwo.cn/ksong.s` | 标准 JSON，`musiclist` |
| 榜单目录 | `www.kuwo.cn/rankList` | SSR 里的 `bangMenu:[…]` |
| 歌词 | `newlyric.kuwo.cn/newlyric.lrc` | 异或 + zlib + GBK |
| 评论 | `ncomment.kuwo.cn/com.s` | 标准 JSON，页号 1 起 |
| 收藏的歌单 | `nplserver.kuwo.cn/pl.svc?op=getlikeinfo` | 明文 `uid`/`sid`，`result=="ok"` |
| 「我喜欢」 | `pl.svc?op=pl3_getuserlists` / `pl3_getlist` | **GET** 无 body，`errcode=="0"` |
| 红心写入 | `pl.svc?op=pl3_add` / `pl3_delete` | **POST** + 紧凑 JSON |

## 3.1 收藏的歌单（`getlikeinfo`）

静态分析依据：KwMusicDLL `FavListsFetcher`（`0x103a8eb0`），解析回调 `0x103a9360`。
客户端等价请求（**明文参数，不加密**）：

```
GET {favlistshost}/pl.svc?op=getlikeinfo&encode=utf-8&uid=<uid>&sid=<sid>
    &pn=undefined&rn=1000000&type=PLAYLIST
```

- `favlistshost` 默认 `http://nplserver.kuwo.cn`；
- `rn=1000000` 一次拉全量，客户端不分页；
- 成功判定是 **`result == "ok"`**（注意与登录的 `succ` 不同）；
- `total < 1` 视为「空但成功」；
- 条目字段：`id` / `muiscnum`（**服务端拼写如此**，不是 `musicnum`）/ `state` /
  `uid` / `name` / `pic` / `uname` / `intro`；
- `state` 只写入客户端结构体 `+0x08`，不参与任何过滤，本实现不给它附会语义；
- 未登录 / sid 失效 → `{"result":"fail","reason":"USER_INVALID"}`（缺 sid 是
  `PARAM_ERROR`）。实现里 `USER_INVALID` **不作为「空列表」处理**，而是抛错让
  收藏页走错误态 + 重试，避免「收藏突然没了」的误判；
- `getlikeinfo` **不需要** `Cookie: kwreqinfo`（实测带与不带结果一致）。

歌单封面 `pic` 是**后缀**尺寸（`//img1…/x_150.jpg`）且常为协议相对 URL，
`kwCover` 对后缀尺寸与路径段尺寸（`/150/`）两套规则都做了归一。

## 3.2 歌单曲目（`getlistinfo`）

客户端模板（`CMyPlaylistPage::_QueryMylistIntroduction`，`0x10470360`）：

```
op=getlistinfo&pid=<pid>&loginuid=<uid>&uid=<uid>&pn=0&rn=0&encode=utf-8&keyset=pl2012&src=pc_kwmusic
```

**取曲目时必须额外带 `vipver=1`**：缺它服务端只回 `total` 而 `musiclist` 恒空，
表现成「收藏的歌单点进去永远没有歌」（2026-12-15 实测）。`pn` 是偏移量、
`rn` 是页大小。`keyset=pl2012` / `src=pc_kwmusic` / `vipver=1` 缺一不可。

## 3.3 「我喜欢」：新云同步（`pl3_*`）

「我喜欢」不是独立接口，而是**云列表**里 `type == MYFAVORITE` 的特殊歌单，由
独立模块 `KwModNewCloudSync.dll`（导出 `AfxGetNewCloudSync`）同步。它与 §3.1
的旧接口是两套完全不同的协议：

| | 旧接口 | 新云 |
|---|---|---|
| 方式 | GET + 明文参数 | **POST** + JSON body |
| 能力 | 只到「收藏的歌单」 | 用户全部列表（含 `MYFAVORITE`） |

统一参数模板（`0x1001e040`，`op` 后面可再接 `&pid=&sig=&pn=`）：

```
POST http://nplserver.kuwo.cn/pl.svc
    ?op=%s&encode=utf-8&plat=pc&corp=kuwo&uid=%u&sid=%u
    &devid=%d&prod=%s&ttime=%u&source=%s
Cookie: kwreqinfo=…
body: JSON（{} 与带 data 的形态都见过）
```

用到的两个 op：

| op | 业务 | 关键响应字段 |
|---|---|---|
| `pl3_getuserlists` | 拉用户全部列表 | `plist[]`（`pid`/`title`/`type`/`musicnum`/`sig`） |
| `pl3_getlist&pid=&sig=&pn=` | 拉某列表某页歌曲 | `info` / `musiclist` / `pagenum` / `songchange` / `sig` |

- 成功判定是**顶层 `errcode == 0`**（`reason` 给失败原因）；
- 未登录 / sid 失效 / 参数不合法统一回 `errcode=603`（`reason: param error`）→
  实现里视为「登录态失效」，抛错而不是返回空列表。

### 实测修正（2026-12-15，真实账号，推翻了静态分析的部分推断）

用真实 websid 跑通全链路后，有四处与文档推断不同，**都已在实现里改对**：

1. **`devid` 不能为空**：模板里是 `%d`，传空串一律 `errcode=603`。设备号未注册时
   必须补 `0`（与取流的 `uid=` 处理一致）。
2. **`op` 里的 `&pid=&sig=&pn=` 是协议的一部分**，不能做 query 编码
   （`&pid=` 被编码成 `%26pid%3D` 时服务端解析不到 op，返回空/603）。
3. **歌曲在 `info.musiclist`**，不是顶层 `musiclist`（顶层恒为空数组）。
4. **`pl3_getlist` 不带 `pn` 时一次返回整张列表**，`pagenum` 是总页数；
   而带 `pn=1` 反而返回**空**——页码语义与旧接口 `getlistinfo` 的偏移量不同，
   不能套用「从 1 开始翻页」。实现里首页不带 `pn`，仅在 `pagenum > 1` 时按
   `pn=2..pagenum` 补拉。
5. **歌曲字段与旧接口 `musiclist` 完全一致**（`id`/`name`/`artist`/`album`/
   `duration`/`MINFO`/`fpay`/`albumpic`），不是拆包文档 §3.1 列的客户端结构体
   字段（`rid`/`song`/`nsig1`…）。实现直接复用 `kwSongFromLegacy`，并保留
   `rid`/`song` 作兜底。

> 另：`pl3_getlist` 只能读**当前账号自己的**列表——拿公开歌单 pid 去请求会
> 返回 `errcode:0` 但 `musiclist` 为空（`total` 也是错的），不要用它读别人的歌单；
> 公开歌单继续走 §3.2 的 `getlistinfo`。

### 红心写入（`pl3_add` / `pl3_delete`）

静态分析依据：`KwMusicDLL` 的 `webapi_DoFavSong`（`0x10121d30`）→ `InsertSong1`
（`0x10219c80`）/ `DeleteSong2`（`0x10214970`）→ 任务投递 `0x10238bd0` →
`KwModNewCloudSync` 打包 `0x1000eac0`。详细链路见拆包文档
`work/kuwo-nsis-20261212/analysis-heart-write.md`。

请求体按客户端 `Json::FastWriter` 精确复刻（键按字典序、紧凑无空格、末尾 LF）：

```
pl3_add    {"data":[<rid>],"pid":<我喜欢列表 pid>,"pos":0}\n
pl3_delete {"data":[<rid>],"pid":<我喜欢列表 pid>}\n        ← 没有 pos
```

- `pid` 只能来自 `pl3_getuserlists` 里 `type == MYFAVORITE` 的列表 `id`，**不是**
  旧接口 `getlikeinfo` 的 `abslist[].id`（那是公开歌单）；
- 客户端本地 `pid == 0` 时 packer 返回 4、**根本不发请求**，实现里同样提前拒绝；
- `data` 是数字数组，`MUSIC_123` / `MP3_123` 前缀会被剥掉后转数字；
- 成功判定是 `errcode` 转字符串小写后恰为 `"0"`（不是 `result == "ok"`）；
- `pl3_add` 成功时客户端只检查 `errcode`，不读其它字段；`pl3_delete` 成功后
  客户端会再排一个 `pl3_getuserlists` 刷新任务。

**实测（2026-12-15，真实账号）**：`1 首 → pl3_add(228908) → 2 首（含新曲）→ pl3_delete → 1 首`，
往返正确。

### 实现边界

- **读操作是 GET**：`pl3_getuserlists` / `pl3_getlist` 无 body；只有写操作是
  POST + JSON（客户端按 `enWerb` 切换）；
- 歌单管理写操作（`pl3_addlist` / `pl3_editlist` / `pl3_deletelist` /
  `pl3_sortlist` / `pl3_sort`）报文尚未逐项复核，仍按「不支持」处理。

## 4. 歌词（`newlyric.lrc`）

```
tp=content\r\nlrcx=1\r\n…其它头…\r\n\r\n<zlib>
```

- `lrcx=0`：解压即 GBK 编码的 LRC；
- `lrcx=1`：解压后仍是 Base64，解码再用 `yeelion` 循环异或 → 带
  `<offset,duration>` 字级标记的 GBK LRC；
- `[kuwo:127]` 声明 `offset=12` / `offset2=7`，按 `|a±b| / (2×offset)` 换算。

Dart 标准库没有 GBK，码位表由 `app/tool/gen_gbk_table.dart` 在开发机用
`iconv` 导出为 `core/gbk_table.dart`（生成物勿手改）。

## 5. 登录

- 扫码：`i.kuwo.cn/qrlogin/token` 取 token，`qrlogin/qrcode/pc/{token}` 直接返回
  PNG 字节；轮询 `check` → `checkScan` → `checkCancel`。
- 账号 / 短信 / 自动续期：`pc.i.kuwo.cn/US_NEW/kuwo/{login_kw,login_sms,auto_login}`，
  参数走登录密钥 DES。
- 会话键 `kuwo`，设备键 `kuwo_device`（退出登录保留设备，避免被当设备农场）。

## 6. 已知限制

- 「我喜欢」读写都走新云同步（读 GET / 写 POST），见 §3.3；收藏页的
  「收藏的歌单」仍用旧 `getlikeinfo`；
- 歌单管理写操作（新建 / 改名 / 加删歌）未实现（报文未复核）；
- 没有歌单管理写接口（新建 / 改名 / 加删歌）：字符串表里 `pl.svc` 只出现
  `getlistinfo` / `getlikeinfo` / `verifykeyword`，且 `verifykeyword` 的查询参数是
  运行时拼接（模板以 `&` 结尾），参数名不在证据里，暂不实现；
- 评论只有读取（热门 / 最新），发表 / 回复 / 点赞 / 删除未开放；
- 排行榜目录解析的是官网 SSR 数据，页面结构变化会整表失效（有单测锚解析逻辑）。

## 7. 复验方式

```bash
cd app
flutter test test/kuwo_crypto_test.dart test/kuwo_api_modules_test.dart \
             test/kuwo_comment_lyric_test.dart
dart run tool/kw_smoke.dart                                  # 联网冒烟
flutter test test/kuwo_e2e_manual_test.dart --run-skipped    # 端到端（联网）
```

收藏链路需要一个真实登录账号才能看到非空结果；未登录时收藏页显示登录引导，
`sid` 失效时显示错误态 + 重试（不是空列表）。

静态分析的原始记录在拆包目录（只读证据，不改）：

- `work/kuwo-nsis-20261212/analysis-playlist-favorite.md`（收藏歌单 / `getlikeinfo`）
- `work/kuwo-nsis-20261212/analysis-mylove-cloudsync.md`（「我喜欢」/ `pl3_*`）
