// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// KW 接口地址 / 固定参数。
///
/// 分两类，来源不同：
///
/// 1. **PC 客户端协议**（`nmobi` / `pc.i` / `loginserver` / `i.kuwo.cn` /
///    `musicpay`）——拆包静态分析得到的原生参数模板（实测口径见
///    `docs/kuwo-source.md`）；
/// 2. **旧版 search / 榜单 / 歌词服务**（`search` / `kbangserver` / `nplserver` /
///    `newlyric` / `ncomment`）——这些接口不验签，返回 `'单引号'` 风格的 JSON，
///    字段名全大写。
library;

/// 平台键（`Track.source` / 会话键）。
const kwSourceId = 'kuwo';

/// 设备身份在宿主会话存储中的平台键（与登录会话分离，退出登录不丢设备）。
const kwDevicePlatform = 'kuwo_device';

/// PC 客户端版本号（取流 `prod` 参数）。
const kwClientVersion = 'MUSIC_9.3.4.0_MBOX';

/// 取流入口（DES 加密的 `q=` 参数）。
///
/// 查询串里必须同时带 `f` / `type` / `br` / `rid` 与密文 `q`：服务端先按
/// `type` 分派处理链，命中后才解密 `q`。**只带 `f=…&q=…` 一律 404（空 body）**
/// ——这是 2026-12-15 实测的失败点，别再退回到「path 里写 `?f=pc&q=`」的写法。
const kwFetchUrl = 'http://nmobi.kuwo.cn/mobi.s';

/// 取流接口的明文模板前缀（按 vid 取资源）。
const kwFetchTemplateVid =
    '&from=PC&corp=kuwo&p2p=1&type=get_url_by_vid&sig=0&priority=bitrate'
    '&p2pid=1&src=mbox&apiversion=1';

/// 取流接口的明文模板前缀（带签名转换，按码率/格式取）。
const kwFetchTemplateSign =
    '&from=PC&corp=kuwo&p2p=1&type=convert_url_with_sign&sig=0'
    '&priority=bitrate&surl=1&src=mbox&apiversion=1';

/// 免登录取流（网页/车载端协议，**明文参数**，VIP 档位会被降级）。
const kwMobiLegacyUrl = 'https://mobi.kuwo.cn/mobi.s';

/// 免登录取流伪造的客户端来源（车载端标识）。
const kwMobiLegacySource = 'kwplayercar_ar_6.0.0.9_B_jiakong_vh.apk';

/// 扫码登录：取 token / 二维码 / 轮询。
const kwQrBase = 'http://i.kuwo.cn';

/// 账号 / 短信 / 自动登录入口。
const kwLoginUrl = 'http://pc.i.kuwo.cn/US_NEW/kuwo/login_kw';
const kwSmsLoginUrl = 'http://pc.i.kuwo.cn/US_NEW/kuwo/login_sms';
const kwSendSmsUrl = 'http://pc.i.kuwo.cn/US_NEW/kuwo/send_sms';
const kwAutoLoginUrl = 'http://pc.i.kuwo.cn/US_NEW/kuwo/login/auto_login';
const kwVirtualUserUrl = 'http://pc.i.kuwo.cn/US_NEW/kuwo/vuser';

/// 会话校验。
const kwSessionValidateUrl =
    'http://loginserver.kuwo.cn/u.s?type=validate_ext&req_enc=utf8&res_enc=utf8';

/// 旧版搜索服务（歌曲 / 专辑 / 歌手 / 歌单 / 专辑详情 / 歌手曲目）。
const kwLegacySearchUrl = 'https://search.kuwo.cn/r.s';

/// 歌单详情。
const kwPlaylistDetailUrl = 'https://nplserver.kuwo.cn/pl.svc';

/// 排行榜目录页（榜单菜单内嵌在 SSR 数据里）。
const kwRankPageUrl = 'https://www.kuwo.cn/rankList';

/// 排行榜歌曲（旧版榜单服务，无需登录）。
const kwRankSongsUrl = 'https://kbangserver.kuwo.cn/ksong.s';

/// 热门单曲榜单 id。
const kwHotRankId = '16';

/// 歌词。
const kwLyricUrl = 'https://newlyric.kuwo.cn/newlyric.lrc';

/// 评论（移动端接口，返回标准 UTF-8 JSON）。
const kwCommentUrl = 'https://ncomment.kuwo.cn/com.s';

/// 评论接口的客户端标识。
const kwCommentProd = 'kwplayer_ar_10.5.2.0';

/// 音质档位 → 取流 `br` 参数（`<码率>k<格式>`）。
///
/// 客户端按 `%dk%s` 拼 br；免登录时高码率会被服务端降级到 128k/pcm 档。
const kwQualityBr = <String, String>{
  'lq': '128kmp3',
  'sq': '192kmp3',
  'hq': '320kmp3',
  'lossless': 'flac',
  'hi-res': '2000kflac',
};
