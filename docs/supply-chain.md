# 发布供应链与 CI 加固

发布流水线（`.github/workflows/`）的供应链防护现状与**信任根取向**，对应 [security-review-2026-10-11](archive/security-review-2026-10-11.md) 第五批（SEC-21 … SEC-28）与 SEC-08
（原生完整性清单）。发布总流程见 [AGENTS.md §发布与签名](../AGENTS.md)。
## 1. 已落地
| 项 | 措施 | 位置 |
| --- | --- | --- |
| SEC-21 | 所有 GitHub Actions 依赖 **pin 到 40 位 commit SHA**（含签名作业），不用可变主版本标签 | `build-all.yml`、`actions/build-linux/action.yml`、`security-audit.yml`、`codeql.yml` |
| SEC-22 | `protect-main` 开启 **Require review from Code Owners**：CI/签名/打包/水印等关键路径改动无法被非 owner 自合并（owner 为 bypass actor） | GitHub ruleset + `.github/CODEOWNERS` |
| SEC-23 | `release` 作业在签名前**校验发版 tag 指向受保护长分支**（`main` 或 `ArchoeraOS`）的祖先提交，否则拒绝签名 | `build-all.yml` release 作业 |
| SEC-24 | tag 名经 **`$GITHUB_REF_NAME` 环境变量**注入，`run:` 内不再内插 `${{ github.ref_name }}` | `build-all.yml` |
| SEC-25 | 生成 **CycloneDX SBOM**（产物侧原生库 + 各生态锁文件合并），与**全部**资产一并签 `.sig1` 并列入 `SHA256SUMS`；另写**构建溯源 attestation**（`actions/attest-build-provenance`，Sigstore/OIDC） | `build-all.yml` release 作业、`app/tool/gen_sbom.sh` |
| SEC-26 | **各生态漏洞扫描**（`cargo audit` / `govulncheck` / `dotnet list package --vulnerable`）；Dependabot 配置保留但**版本更新已停用**（见 §3） | `.github/dependabot.yml`、`security-audit.yml` |
| SEC-27 | CI 跑**完整 `flutter test`** + vault 用例（指向测试二进制）+ songloft 的 `go test` | `actions/build-linux/action.yml` |
| SEC-28 | **发布依赖门禁**：Linux 打包前逐 ELF 校验 NEEDED / `$ORIGIN` / 内嵌库实际解析位置，未登记系统依赖与 `libssl/libcrypto` 直接依赖即失败；随后 Xvfb + 临时 HOME/XDG 真实启动（`LD_BIND_NOW`）；报告写入 `ARCHOERA-DEPENDENCIES.txt` | `packaging/linux/build-release.sh`、`packaging/macos/build-release.sh`、`packaging/windows/build-release.ps1`、`actions/build-linux/action.yml`、`packaging/linux/package.sh`、[依赖门禁](release-dependency-guard.md) |
| SEC-08 | **build → sign → package** 三段：受保护 environment 的 `sign` 作业在封包前对原始产物的 `ARCHOERA-NATIVE-MANIFEST.txt` 做 **key1 ECDSA/SHA-256 分离签名**（`.sig1`），随后 package 作业把带签名的原始产物打进全部安装包；运行期内嵌公钥验签 + 摘要 | `build-all.yml` 的 `sign` 作业 + `app/tool/sign_native_manifest.sh` |
| 作者确认 | `protect-main` 要求 **`author-confirm` 必需检查**：PR 作者本人评论 `/confirm` 后工作流在最新 head commit 写入 `author-confirm` 成功状态（commit status）；Code Owner 批准不能替代，新提交需重新确认 | `.github/workflows/pr-author-confirm.yml` + GitHub ruleset |
## 2. 信任根：应用层 key1 清单 + 分发渠道（2026-10 定稿）
**OS 代码签名不推进**：Windows **Authenticode**、macOS **公证（notarization）** 因成本与步骤不可得，已**不再列为计划项**。
### 2.1 应用层 key1 签名的原生完整性清单（F5）
- `native/` 全部文件（含 vault 二进制）构建期生成 SHA-256 清单 `ARCHOERA-NATIVE-MANIFEST.txt`，由 **key1（ECDSA P-256 / SHA-256）** 签为 `ARCHOERA-NATIVE-MANIFEST.sig1`。
- 流水线按 **build → sign → package** 拆段：
  1. build 作业只产出未封包原始产物（Linux bundle / macOS `.app` / Windows Release）并上传 artifact；
  2. 受保护 `release` environment 的 `sign` 作业（仅 tag 发版、九项全选）对原始产物的清单签名，产出 `*-signed` artifact；
  3. package 作业在签名之后才封包（deb / rpm / pkg.tar.zst / AppImage / flatpak / nixos tar / DMG+zip / Windows Inno + 便携 zip），因此**所有正式发布包内均含 `.sig1` 与公钥**。
- 运行期 `NativeIntegrity` 用**二进制内嵌公钥**（`app/lib/app/watermark.dart`）**先验签、再逐文件比对摘要**，**fail-closed**；vault 二进制在 spawn 前亦经该校验（取代可伪造的
  `PROD-*` marker 作主防线）。**用户可离线核验**：用随发布分发的公钥（`ARCHOERA_PUBKEY.pem` / `watermark_pub.pem`）验 `.sig1` 与清单，无需信任服务器。
- 非发版路径边界：手动 `workflow_dispatch` 与 Nightly 没有 release environment 的 key1，不运行 `sign` 作业，package 作业回退未签名原始产物（运行期 hash-only 提示）；`ARCHOERA_VAULT_BIN` 显式指定且 dev 无清单时跳过。
### 2.2 分发渠道信任
正式发布的 deb / rpm / AppImage / flatpak / pkg.tar.zst / nixos tar / DMG / zip / Windows Inno `.exe` 均在签名阶段**之后**封包，内部已带 key1 签名的原生完整性清单；
发行版包管理器签名（deb / rpm / flatpak 等）与全部资产的外层 `<asset>.sig1` 仍作为分发渠道校验保留。官方产物仅以本仓库 GitHub Releases 为准，非官方渠道产物不背书。
### 2.3 残余（如实声明，勿误判为已防护）
- **硬上限**：验证逻辑运行在**可被替换的进程**里——**替换主程序 / 同用户运行期注入主程序**无法用应用层清单防住；无 OS 代码签名、无硬件根（TPM / Secure Enclave）时无解。
- `.sig1` / 清单只证明「**key1 签了这份字节**」且「**这些文件与签名清单一致**」，**不证明构建来源可复现**。
- **每个构建作业自带溯源**：当前 attestation 仅在 `release` 作业对**最终发布字节**生成；更严格做法是在各构建矩阵作业内即时 attest（需每作业 `id-token: write` /
  `attestations: write`），属后续增强。**可复现构建**：未做 bit-for-bit 验证。macOS 产物为 **ad-hoc 签名**（`CODE_SIGN_IDENTITY = "-"`），不再期待公证。
> 与 `vault-security-notes.md`「信任根边界」一致：上述残余是**已声明的威胁模型硬上限**，非「待兑现承诺」。
## 3. 维护要点
- 升级 Actions 时**保持 SHA pin**（pin 到目标版本 tag 对应的 40 位 commit SHA）；新增任何 `uses:` 一律 pin SHA；`run:` 内**禁止**内插 `${{ github.* }}`（用环境变量）。
  `dtolnay/rust-toolchain` 因 pin 到 SHA，工具链经 `with: toolchain: stable` 指定。
- **依赖升级：定期手动同步**（2026-10-13 起）。Dependabot 版本更新已全量停用（各生态 `open-pull-requests-limit: 0`）：它会在缺少国内镜像的解析环境下重写 `app/pubspec.lock`
  （把 89 处 host 从 `pub.flutter-io.cn` 全量改回默认源）并批量开跨大版本 PR。改由维护者在本机（保留镜像）升级，跑通 `cargo test` / `go test` / `dart analyze lib` /
  `flutter test` 后再提交；恢复自动化时把对应生态的 `open-pull-requests-limit` 改回正整数。
- **SBOM（SEC-25）**：`bash app/tool/gen_sbom.sh <artifacts_dir> <repo_root> <version> <out>` 用 pin 版本的 syft（CI 内下载后按官方 `*_checksums.txt` 校验 sha256）扫「产物 + 锁文件」，
  再由 `app/tool/sbom_normalize.py` 归一化（主体标为 `ArchoeraMvsync <版本>`、去掉 `type: file` 条目与绝对路径、按 purl 去重、根节点展开全部组件）。**新增依赖生态必须同步往
  脚本里加锁文件**，否则该生态会从 SBOM 消失（脚本打印「缺少依赖清单」）。已知边界：`licenses` 只有产物侧二进制自带的少量信息——锁文件不含许可字段。
- **.NET 依赖清单**：`app/core/{scanner,indexer}/packages.lock.json`（`dotnet restore --use-lock-file` 生成，已入库）——SBOM 的 .NET 覆盖与 `dotnet list package --vulnerable`
  都以它为准，依赖变更后随 PR 更新。
- `release` 作业的 Environment 人工审批（`release`）是签名的最后一道人工门；SEC-23 的 tag 祖先校验在其之前拦截「tag 指向未评审提交」。
- **PR 作者确认**：`author-confirm` 由 `.github/workflows/pr-author-confirm.yml` 产生，只接受 PR 作者本人的 `/confirm` 评论、不 checkout PR 代码；新提交不继承旧确认。修改
  workflow 名称或检查上下文时必须同步 ruleset，否则永久阻塞合并。写入的是 **commit status**（`context=author-confirm`）而非 check run——合并判定只统计与该 PR 关联的 check
  suite，issue_comment 触发的 REST check run 会落进无关 suite，必需检查永远停在 `Expected`。
- **漏洞处置**：`security-audit.yml` 每周对 Rust crate（vault-rs / shell / tempo-rs / scraper-crypto）跑 `cargo audit`、对 Go 模块（songloft）跑 `govulncheck`；确属**不适用**的公告
  才可 `ignore` 放行，且须在 workflow 注释写明理由（如 RUSTSEC-2023-0071：`rsa` 仅用于公钥加密、不持私钥）。
- **CodeQL**：`cpp/*` 现状 **44 fixed / 0 open / 0 dismissed**。vendored 第三方库告警不进入告警面：`kernel/c/stb_vorbis.c` 的 1 条指针溢出由 `paths-ignore` 排除；`include/miniaudio.h`
  的 35 条整数乘法提升因 CodeQL 对 `#include` 进 `src/*.c` 的头文件不生效，改由 `.github/codeql/filter_sarif.py` 上传前按 SARIF 主位置路径剔除。`upload-sarif` 的 `category`
  必须与 analyze 默认分析键（`.github/workflows/codeql.yml:analyze`）一致。自研目录（`src/`、`kernel/*.zig`、`app/native/**`）**不得**加入 `paths-ignore` 或 SARIF 过滤清单。
## 4. 已知风险与例外
以下条目是**已评估并接受**的已知风险（或误报/不适用），集中登记避免被误判为「尚未发现」或「已修复」；新增例外须同样写明理由、影响面与复核条件。

- **第三方音源明文 HTTP 端点——上游既定行为，MITM 可篡改内容**：`http://login.user.kugou.com`（短信验证码发送，见 `app/lib/services/kugou/kugou_request.dart`）、
  `http://lyrics.kugou.com`（歌词搜索）、`http://mobilecdn.kugou.com`（歌曲搜索）、`http://aqqmusic.tc.qq.com`（QM 媒体直链）均走**明文 HTTP**：这是**上游服务的既定行为**，
  客户端无法单方面改 TLS。影响面：同网络路径上的 MITM 可**篡改歌词/媒体内容**，也可能观察到查询参数（关键词、查询串中的手机号）。**不触及本地凭据保险库**：vault 全本地、文件权限
  `0600`、敏感缓冲释放前 `zeroize`，上述明文请求不携带 vault 内的令牌/密码。上游若提供 https 端点应**优先替换**。
- **`os/vm/mkosi.key` 从未入库（提醒）**：本地镜像构建密钥被 `.gitignore` 的 `*.key` 规则覆盖，`git ls-files` 中不存在。维护者**不要**用 `git add -f` 强加——一旦入库即使后续删除
  也留在历史里，需整条历史重写才能清除。
