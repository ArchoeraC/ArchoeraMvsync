# 跨平台通用内存管理与剪裁能力建议（SUPERSEDED）

> ⚠️ **SUPERSEDED（已被取代，勿据此实施）**——本文为早期设计稿，其 §3/§4/§5 主张的运行期提权
> （UAC / `osascript` / `AuthorizationServices` / `sudo` / `pkexec`）与 `drop_caches`（需 root）直接违反
> `AGENTS.md`「运行期一律不得请求提权…需要提权才能实现的能力**放弃或降级**」，也违反 `CONTRIBUTING.md`
> §2.2「禁止非 FFI 大运行时（Node/Python/**JVM**）」——文中建议用 **Kotlin Multiplatform（JVM）** 承载核心逻辑
> 同样被禁。**现行口径以 `MEMORY_AND_TRIMMING_DEEP_DIVE.md` 为准**（已明确「本项目无提权面…不引入系统级
> purge / 提权」）。本文只保留抽象视角供参考（见 `security-review-2026-10-11.md` SEC-28）。

## 保留的抽象结论

**能力分层：跨平台 = 只在最底层换实现。** 目标是借鉴某桌面播放器的四层内存能力（L1 进程工作集压缩、
L2 系统级 purge、L3 磁盘缓存上限 + LRU + 可迁移目录、L4 GPU/显存预算 + LRU + 原子换档），把它从
「Windows / JS / PowerShell 强绑定」泛化为可分层的设计。分析结论是：真正「跨平台难做」的只有 L1 + L2
（OS 底层内存语义），L3/L4 与调度/阈值/前台保护策略本身就是平台无关逻辑。

由此得到一条被后续文档沿用的原则：**UI 各平台各写；平台无关的「预算 / 淘汰 / 调度策略」共享一份；
只有真正触碰 OS 原语的最底层按平台各写 adapter**。这也是本项目最终选择「Dart 侧策略 + 原生 FFI 原语」的
同一思路（只是共享层换成 Dart 而非 Kotlin）。

其他仍成立的纪律（已并入现行内存规划）：能力探测先行、无该能力时语义降级（隐藏/置灰而非报错）、
度量不能假装精确（拿不到精确值就退回「已触发 + 前后 RSS 对比」并标注来源）、
**默认不开提权/系统级释放**、前台可见时不做激进释放、阈值 + 冷却窗口 + 在途互斥门控。

## 已废弃主张（切勿复活）

- **运行期提权**（UAC / `sudo` / `pkexec` / `AuthorizationServices`）触发系统级 purge；
- 用 `NtSetSystemInformation` / `echo 3 > /proc/sys/vm/drop_caches` 清系统页缓存；
- 用 Kotlin Multiplatform（JVM）承载核心逻辑——本项目禁止非 FFI 大运行时；
- 把「清系统缓存」「清待机页列表」登记为能力项。
