# 安全评审问题台账（2026-10-11 起 · 归档）

> 状态：**全部批次已处置**——第一批（文档澄清 SEC-04/07/14/15/17/18/19/28/29/30）、
> 第二批（凭据统一 SEC-01/02/03）、第三批（防护加固 SEC-05/06/08/09/34）、第四批（功能面
> SEC-10/12/13/16/30/31/32）、第五批（发布供应链 SEC-21～27）、第六～八批（残留代码、架构收敛、
> 红队复验 SEC-35～38/41～47）、第九批（宿主进程硬化 SEC-48）均已完成并加回归。
> 范围：**文档层 + 配置层评审**（CI / 打包 / 工具脚本 / hooks / 平台能力），第二轮扩面到发布供应链与子系统；
> 判定为「文档或配置可推出的风险」，真实可利用性须经代码审计与真机复现。行号会漂移，以章节标题为准。
> 关联规范：`vault-security-notes.md`、`vault-scheme-comparison.md`、`credential-vault-plan.md`、
> `device-bound-vault-plan.md`、`SECURITY.md`。**编号即外部引用锚点：新增发现追加编号，不删旧项**。
> 评审口径：`❌ 未提` = 当时文档未把该风险列入声明；`⚠️ 高估` = 文档提到但定性高于实际效力。

## 1. 问题台账

| ID | 级 | 问题 | 结论 / 状态 |
|---|---|---|---|
| SEC-01 | 高 | 第二套密钥体系（`secret.key` + `user.db` `enc:v1:`）未纳入 vault | 已修复（0ee148f2，补强 eaf4d061）：Subsonic 凭据改由 vault 承载 |
| SEC-02 | 高 | v4-file 单因子 + 主密钥经 `ARCHOERA_VAULT_SECRET_KEY` env 传递 | 已修复（bb7d5787）：该 env 随重构移除 |
| SEC-03 | 高 | 启动预取全量明文常驻 Dart 堆，与「用后即弃」矛盾 | 已修复（实际为：`preloadSecrets()` 去批量解密、`loadSecret(id)` 按需单条、不写回 UI 状态）。**残余**：Dart `String` 不可 zeroize，单条明文在一次会话内短暂驻留（架构性） |
| SEC-04 | 高 | PROD marker 被写成「二进制替换主防线」，实为可伪造字符串 | 已修复（ed17b5f1）：定性改为「仅防测试构建误用」，完整性由 SEC-08 清单承接 |
| SEC-05 | 中 | `vault.lockout`/`vault.auth`/`vault.marker` 同用户可写 → 退避/锚点/崩溃标记可绕过 | 已修复（文档 + crypto 模式退避内嵌 `master-share`）。**残余**：slots 模式（m1/m2a/m2b）份额现场派生，退避仍回退明文 `vault.lockout` |
| SEC-06 | 中 | Argon2id KDF 参数（m/t/p）无加载上限 → 解锁前内存/CPU DoS | 已修复（840e6775）：上下限 `m≤256 MiB / t≤16 / p≤8`，握手前即拒 |
| SEC-07 | 中 | `ARCHOERA_VAULT_PARENT_OK` 由发起方注入 → 血缘/握手可自造 | 已修复（F3）：env 完全移除，改由 OS 提供父 pid + 可执行文件路径比对。**残余**：同用户可在预期路径放自造二进制（L4 硬上限） |
| SEC-08 | 中 | FFI 库 / 二进制按文件名加载 → 加载顺序劫持 | 已修复：构建期 SHA-256 清单 → 升级为 **key1 签名清单**（`ARCHOERA-NATIVE-MANIFEST.sig1`，内嵌公钥验签 fail-closed），vault spawn 前校验。**残余**：主程序自身无法自证 |
| SEC-09 | 中 | 全链路日志无脱敏，vault stderr 转发入明文日志 | 已修复（be7847b4 + 单字母查询键 `p/t/s` 上下文掩码，原生 `archoera_log_scrub` + Dart `Log.scrub`） |
| SEC-10 | 中 | MCP 访问密钥明文落 `prefs.json`；局域网模式为明文 HTTP | 已修复（a39ffd41 + 密钥改存 vault）。HTTP 面靠「文档明确不防同用户进程」声明 |
| SEC-12 | 中 | 原生 HTTP 客户端重定向未限制降级/内网/非官方主机 | 已修复（831a541b） |
| SEC-13 | 中 | 设备指纹与项目红线（禁设备指纹）冲突 + 隐私政策未披露 | 已修复（a39ffd41）：口径修订 + 隐私披露；重构后不再采集设备指纹 |
| SEC-14 | 低 | vault 安全声明 env 清单不完整 | 已修复（ed17b5f1） |
| SEC-15 | 低 | OS 份额共享只写「应用副本覆盖」，未写「第三方应用可读」 | 已修复（ed17b5f1；2026-10-14 Linux libsecret 真实现后补写「Secret Service 无客户端侧 ACL」残余） |
| SEC-16 | 低 | 迁移/模式切换跨存储的崩溃一致性未列风险 | 已修复（a39ffd41 + 代码补强）：`init` 后自验证口令、失败回滚快照，且「先持久化方案再丢弃旧容器」 |
| SEC-17 | 低 | `architecture` 内部残留（`sessions` 表已废弃 vs cookie 落点） | 已修复（ed17b5f1） |
| SEC-18 | 低 | 归档评分件与现行口径不一致（明文密码/无哈希/`GetUsers`） | 已修复（ed17b5f1）：归档件已加时效标注 |
| SEC-19 | 低 | 测试后门 `ARCHOERA_VAULT_INSECURE_FILE_STORE` 无删除里程碑 | 已修复：`InsecureFileStore` 已删除，测试改用生产 `FileStore` |
| SEC-21 | 中 | Actions 依赖按可变主版本标签固定、未 pin SHA | 已修复（8e0aee31） |
| SEC-22 | 中 | 关键路径无强制评审（Required approvals=0，CODEOWNERS 不生效） | 已修复（8e0aee31）：ruleset 开启 Require review from Code Owners |
| SEC-23 | 高 | 发版 tag 可指向未评审提交 → CI 构建并签名攻击者代码 | 已修复（8e0aee31）：release 作业校验 tag 祖先 |
| SEC-24 | 中 | 标签名直接内插进 shell（命令注入反模式） | 已修复（8e0aee31）：改用 `$GITHUB_REF_NAME` |
| SEC-25 | 中 | 无构建溯源/SBOM；macOS 仅 ad-hoc、Windows 未签名 | 已修复（8e0aee31 provenance + SBOM）。**OS 代码签名改为不推进**：应用层 key1 签名清单为信任根，分发靠包管理器签名 / 外层 `.sig1`。**残余（硬上限）**：替换主程序、同用户运行期注入不可防，无 OS 签名/硬件根时无解 |
| SEC-26 | 中 | 无依赖漏洞扫描 | 已修复（8e0aee31：`dependabot.yml` + `security-audit.yml`） |
| SEC-27 | 中 | CI 测试面过窄（仅冒烟） | 已修复（8e0aee31，当时补全）。**现行口径反转**：CI 不跑任何测试，测试门禁移交本地（见 `AGENTS.md` §2/§4） |
| SEC-28 | 中 | 过时设计稿主张运行期提权 + JVM 核心（违反红线） | 已修复（ed17b5f1）：已标 SUPERSEDED 并归档 |
| SEC-29 | 低 | 平台能力文档与现行架构/红线冲突（纯 Dart/插件通道 vs 原生桥接） | 已修复（ed17b5f1） |
| SEC-30 | 低 | `SystemLocation` 敏感权限缺授权/可关闭语义 | 已修复（a39ffd41）：四项权限门禁写入契约 |
| SEC-31 | 中 | deep link 与 `apl_reveal_path` 外部输入校验未声明 | 已修复（57ff8c8c） |
| SEC-32 | 中 | Subsonic 认证/传输模式未定义（token vs 明文密码、http vs https） | 已修复（a39ffd41） |
| SEC-34 | 低 | 多运行时同进程的信号处理器/全局符号冲突 | 已修复（bb7d5787）：风险与约定入文档 |
| SEC-35 | 中 | Rust 版 vault 无 `mlock`/`VirtualLock`/`MADV_DONTDUMP`（文档却称「已有」） | 已修复：`src/memguard.rs` 每缓冲独占页锁定 + `MADV_DONTDUMP` + 启动提额，`VmLck>0` 回归 |
| SEC-36 | 中 | Rust 版 zeroize 覆盖不全（get/set 明文、会话主密钥、读者缓冲） | 已修复：明文/口令/主密钥/KEK 收口到 `LockedBuffer`/`Zeroizing`，std 缓冲改自有可零化缓冲 |
| SEC-37 | 中 | 敏感文件写入穿透：`.tmp`/`.bak` 符号链接可指向任意文件 | 已修复：`src/safefile.rs`（读 `O_NOFOLLOW`、写 `O_CREAT\|O_EXCL`、`.bak` 原子写） |
| SEC-38 | 中 | `.tmp` 为 FIFO 时保存路径无超时**永久阻塞** | 已修复：拒绝非普通文件 + 超时回归 |
| SEC-39 | 低 | Windows 无「禁同用户读内存」等价物（`ReadProcessMemory` 不被 ACG/CIG 拦） | **已声明残余**：应用层不可封闭（mlock 只防换页），故 SEC-35/36 是唯一可减少暴露面的手段 |
| ~~SEC-40~~ | — | ~~应用层 `vault.auth` 锚点只写不读~~ | **撤回**：`_verifyAnchor` 每次会话前做 TOFU 比对，且有 e2e 用例（原判定系 grep 大小写失误） |
| SEC-41 | 中 | 沙箱只武装 `serve`，一次性命令未硬化 | 已修复：拆出 `guard::harden_process()`，所有命令入口先硬化；`selftest-seccomp list` 逐条自检 |
| SEC-42 | 低 | 「沙箱被攻破」语义未闭环（可观测破坏只退 1） | 已修复：新增 `SANDBOX_BREACH_EXIT=87`，应用侧与信号终止同等判 crash → `exit(86)`；明示不猜测、不删数据 |
| SEC-43 | 中 | 写入侧容量上限缺失 → 一次超限 `set` 后库无法加载（自锁） | 已修复：`encrypt_entry`/`save` 落盘前拒绝（单条 ≤ 4 MiB−16 B、整库 ≤ 16 MiB） |
| SEC-44 | 中 | 退避状态等敏感读取未防护（FIFO 即挂死/OOM） | 已修复：`safefile::read_regular_limited`（读前判长 + 拒非普通文件） |
| SEC-45 | 中 | 并发保存的 tmp 互删竞争（第八批自身引入） | 已修复：临时名改进程唯一 `<file>.tmp.<pid>`，真并发 10 轮 40 次全成功 |
| SEC-46 | 中 | 多会话并发写「最后写者获胜」→ 静默丢更新 | 已修复：语义定为**兼容并发**——`flock(LOCK_EX)`/`LockFileEx` 阻塞式独占（非轮询，崩溃由内核释放），锁文件永不删除 |
| SEC-47 | 中 | App 层直接文件读写未统一校验（阻塞/越界/重定向/OOM） | 已修复：`lib/utils/safe_file.dart` 统一收口（普通文件校验 + 长度上限 + 原子写），21 读/18 写/擦除器全改走 |
| SEC-48 | 高 | 宿主进程未硬化 → 异常退出的 core 转储可能含明文凭据 | 已修复：新增 ABI `apl_harden_process()`（Linux/macOS `RLIMIT_CORE=0`，Windows 关 WER 转储 best-effort），`apl_init` 后立即调用，release 生效。**`PR_SET_DUMPABLE=0`/`PT_DENY_ATTACH` 已撤回**——会打断 vault 父进程血缘校验致凭据库不可用 |

## 2. 已知接受 / 残余风险（并入威胁模型）

- **信任根硬上限**（SEC-25）：替换主程序、同用户运行期注入主程序不可防；无 OS 签名/硬件根时无解。
- **同用户边界**（SEC-39 / SEC-25）：同账号可读进程内存；Linux 由 `ptrace_scope` 默认值、macOS 由
  `task_for_pid` 权限模型阻断，非应用层可封闭。
- **Dart 明文短暂驻留**（SEC-03）：`String` 不可 zeroize，属架构性。
- **slots 模式退避回退明文**（SEC-05）：仅 crypto 模式把退避内嵌 `master-share`。
- **Secret Service 无客户端侧 ACL**（SEC-15）：平台边界，已在 `vault-scheme-comparison.md` §4 声明。
- vault 文档已声明、不重复登记的风险：L1 静态文件窃取、L2 同用户恶意进程、L3 离线爆破、L4 信任根攻破、
  OS 份额覆盖、vault 文件 DoS（`VaultLimits`）、uid 路径遍历（锚点）。

## 3. 红队复验结论（摘要）

范围：本机同用户、非破坏性，覆盖内存驻留、文件系统落盘、沙箱完整性、宿主进程四类路径；具体攻击步骤与
复现细节不在公开文档展开（按 `SECURITY.md` 走私密渠道）。

| 类别 | 结论 | 状态 |
|---|---|---|
| 内存 / core 泄露 | 宿主未硬化时可能带出已解密凭据（SEC-48） | 已修复：仅禁 core + 父进程退出策略 |
| 文件系统落盘 | 符号链接 / FIFO 预置（SEC-37/38/44/45） | 已修复：普通文件校验 + 独占临时名 + 读侧长度上限 |
| 沙箱完整性 | seccomp 逐条自检、一次性命令同样硬化（SEC-41/42） | 已修复并有回归 |
| 同用户边界 | 可读进程内存 / 删退避状态 | **已声明残余**，非应用层可封闭 |
| 方案切换 | 「新口令能否解锁」未自验证（SEC-16） | 已修复：`verifyUnlock` 自验证 + 顺序调整 |

回归落在 `app/core/vault-rs/test.sh`（memguard + 符号链接/FIFO + 沙箱完整性/非自毁 + 黄金夹具 + 并发写）
与 `test-windows.sh`（VirtualLock + 夹具跨 OS 读取）；应用侧 `test/safe_file_test.dart`、
`vault_process_v4_test.dart`。

**原则**：任何异常路径都只拒绝本次操作，**绝不删除用户凭据**；销毁仅保留显式 `destroy` / 设置面板一条路径。
