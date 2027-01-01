# 设备绑定 Vault 规划（BitLocker 式多封装 · 已废弃）

> **⛔ 已废弃 / 已移除（2026-10 重构）**：本文的 **v3 设备绑定（多封装 / `device.seal` / 设备指纹）已随 vault
> 重架构整体移除**——`DeviceEntropy.cs` / `Fingerprint.cs` 删除，命令 `init-device` / `upgrade-device` /
> `switch-mode` / `rebind` / `clear-device-seal` / `set-recovery-password` / `clear-recovery-password` 全部移除，
> `ARCHOERA_VAULT_FINGERPRINT` 环境变量移除。**设备因子**的定位现由 **slots m2a（口令 + 本地 `device.key` +
> 恢复码）** 与 **slots m2b（仅 `device.key`，免密；本机级·较弱）** 承接，但**不再采集任何设备指纹**
> （`device.key` 为每安装随机 32B，非指纹），也不写 `device.seal`。
> 本文仅作**历史审计轨迹**保留，**勿依据本文实施或引用其现状描述**；现行方案见
> `vault-enhanced-scheme.md` / `vault-security-notes.md` / `credential-vault-plan.md`。
> 原文状态：已废弃（末版「实施中」，2026-08-13）。已知缺口：设备指纹红线冲突（SEC-13 已修订口径 + 隐私披露）、
> 迁移崩溃一致性（SEC-16 已声明）——见 `security-review-2026-10-11.md`。

## 1. 原始动机（演进诉求）

| 诉求 | 当时缺口 | 目标 |
|---|---|---|
| 口令验证不应是日常条件 | 口令模式每次会话都要输入 | 本机日常完全免密，口令仅在设备变更时出现 |
| 用户不该为播放器记密码 | 口令是额外记忆负担 | 口令降为**可选恢复因子**；遗忘可销毁重建 |
| 设备变更后可恢复 | OS 模式换设备即丢失份额、只能重建 | 设备变更时经口令恢复，凭据随迁移 |

参考模型为 BitLocker：主密钥被「设备熵封装」（本机自动解锁）+「口令封装」（换机/重装时手动恢复）双重封装，
两者是 **OR 关系**（任一封装成功即解锁）。定位为**显式 opt-in 的增强档**，默认仍是 v1（OS 模式），
设置页开启时须给出「读取本机设备标识、仅存本地、不上传」的隐私提示。

## 2. 安全定位（也是废弃的根因）

软件级设备绑定**不可能做到 TPM 那样的硬件不可导出**：设备指纹（`machine-id` / `MachineGuid` /
`IOPlatformUUID`）本就是可公开读取的系统标识，攻击者拿到 `credentials.vault` + `device.seal` + 指纹后，
按源码即可重建绑定密钥解出熵。因此其真实价值只是「迁移可用性 + 免密体验」，**不是机密性**；
而采集设备指纹又与项目红线「禁止设备指纹 / 持久化设备 ID / 跨会话追踪」（`CONTRIBUTING.md` §2.5）冲突，
隐私政策也未披露。这两点最终导致该方案被弃用，改由「随机 `device.key` + 口令/恢复码」的 slots 模式承接
（无指纹、无跨设备可推导熵）。

## 3. 当年技术方案（速记，仅作溯源）

- 骨架：`K_vault = K ⊕ S`（2-of-2 不变），S 被两种密钥独立密封——① `device.seal` 中
  `seal(S, HKDF-SHA256(设备指纹, salt, info="archoera.device-entropy"))`；② vault 内嵌
  `seal(S, Argon2id(口令))`。本机解锁走 ①，设备变更时 ① 失败则落 ②（错误码 `err NEED_RECOVERY`）。
- 文件：`credentials.vault` v3 头（`magic "AVLT" | version=3 | flags | key_vault | seal_count | seal[]`，
  `kind=1` 口令封装 / `kind=2` 设备熵引用）+ `device.seal`（`magic "AVDX" | entropy_id | salt | nonce |
  sealed_entropy | tag`）；熵本体只存在于解锁后的锁定内存，绑定密钥每次临时派生、不持久化。
- 指纹采集：Linux `/etc/machine-id`→`/var/lib/dbus/machine-id`（备选 hostname+boot_id）、Windows
  `MachineGuid`（备选卷序列号）、macOS `IOPlatformUUID`；逐级 fallback，全失败即视为「设备熵不可用、仅口令路径」。
  指纹漂移不做静默重建——提示「设备标识已变化，输入口令恢复」，恢复后可选择重新绑定。
- 会话层：每次操作 spawn `serve`，会话携带指纹解封熵，一次 HKDF + AES-GCM（不起 Argon2id），
  故无需解锁令牌/口令缓存；设置页有 v1/v2/v3 三档切换条与恢复横幅。
- 迁移：一律「解锁成功后写回」，按「先写可丢弃旁路状态、最后写权威 vault」排序（v1→v2 先落 OS 份额后写 vault；
  v1/v2→v3 先写 `device.seal` 后写 vault；关闭设备绑定先写 vault 后删 `device.seal`），保证任一时刻被 kill
  只残留可忽略的孤儿份额/熵文件，不产生不可解 vault（SEC-16）。

## 4. 验证结论（当时）

本机免密 set/get 通过；伪造不同指纹 → 解封失败 → `NEED_RECOVERY` → 恢复口令解锁且数据一致；熵文件篡改
1 字节 → GCM 认证失败；错误恢复口令触发锁定退避；恢复口令修改后旧口令立即失效、`rebind` 后新指纹免密旧
指纹落恢复流；v1/v2→v3 升级 K 不变、条目沿用不重加密；v1↔v2 互切数据沿用。
