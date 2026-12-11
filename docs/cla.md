# CLA 签署流程（维护者与贡献者指南）

> 状态：v1 · 2026-12-10
>
> 法律文本：[CLA.md](../CLA.md)（个人）与 [cla-entity.md](cla-entity.md)（实体），
> 均取自 **Project Harmony** 官方模板 v1.0（CC BY 3.0），选择 **Section 2.3 Option One**
> （出站许可 = AGPL-3.0-or-later）。授权背景见
> [licensing.md §2.1](licensing.md#21-贡献者授权contributor-license-grant)。
> 本文件是**操作与排障说明**，不构成法律意见。

## 0. 文本来源与许可边界

- **来源**：Project Harmony 的 *Harmony Individual / Entity Contributor License Agreement v1.0*
  （<https://www.harmonyagreements.org/docs/ha-cla-i-v1.pdf>、
  <https://www.harmonyagreements.org/docs/ha-cla-e-v1.pdf>），模板内容按 **CC BY 3.0** 授权。
  本项目只填入了项目方/项目名、提交说明与媒体许可等占位符，选择 **Option One**，
  删除未选用的 Option Two–Five；实质条款未改写，改动说明见两个文本文件的头部注释。
- **不是著作权转让**：两份文本都是 **Copyright License**（而非 Assignment），贡献者保留著作权。
- **AGPL 关系**：CLA 是「贡献者 → 维护者」的**入站**授权，不是对使用者的附加限制；项目对使用者的
  出站许可始终是 **AGPL-3.0-or-later**。Option One 要求维护者只能按提交日项目所用许可
  （即 AGPL-3.0-or-later）再许可贡献，因此不会开启闭源/专有再许可路径。AGPL 本身并不强制要求
  CLA；FSF 的版权转让协议主要面向 GNU 项目，本项目采用 Harmony CLA 是为了留下可核验的贡献
  授权记录，不改变 AGPL 已授予使用者的任何权利。
- 如需改成允许双重许可（Option Five，或显式列出专有许可的 Option Two），必须同步修改项目
  「不提供闭源商业授权」的公开声明，并重新走许可评审；当前**不启用**。
- 两份文本的 §6.1 管辖法律**保持官方占位符 `[JURISDICTION]` 未填**（与官方模板一致，不预设
  任何法域）；维护者如需要可由法律顾问确定后填写。

## 1. 组成

| 组件 | 作用 |
|---|---|
| [`CLA.md`](../CLA.md) | 个人贡献者法律文本（Harmony Individual CLA v1.0，Option One） |
| [`docs/cla-entity.md`](cla-entity.md) | 实体（公司/组织）法律文本（Harmony Entity CLA v1.0，Option One） |
| [`.github/workflows/cla.yml`](../.github/workflows/cla.yml) | 机器人：核验提交者、生成提示、记录签名、维护 `cla` 检查 |
| `cla-signatures` 分支 `signatures/version1/cla.json` | 签名账本（按 GitHub 账号记录，不写入 `main`） |
| PR 模板 / CONTRIBUTING §1 | 对贡献者的入口说明 |

机器人使用 [CLA Assistant Lite](https://github.com/contributor-assistant/github-action)
（Apache-2.0，workflow 中固定到 commit SHA）。签名保存在**本仓库**的独立分支，
因此**不需要额外 PAT / Secret**，只使用 GitHub Actions 内置的 `GITHUB_TOKEN`。

## 2. 贡献者如何签署

1. 打开任意 Pull Request，机器人会发一条带签署短语的提示评论；
2. 在该 PR 评论一条内容为：

   ```text
   I have read the CLA Document and I hereby sign the CLA
   ```

   （英文短语，不区分大小写，允许首尾空白；机器人读取的是 PR 评论全文。）
3. 机器人把签署记录写入 `cla-signatures` 分支，并把该 PR 的 `cla` 检查置绿；
4. 同一 GitHub 账号只需签署一次，后续 PR 自动通过；
5. 若检查未刷新，评论 `recheck` 重新触发。

签署按**账号**而不是按 PR：一个 PR 有多位提交者时，每位提交者都需要各自签署
（维护者 / 机器人白名单除外）。

## 3. 维护者启用清单（首次）

1. **配置窄 Actions 策略（必须）**：GitHub 对公开仓库**默认禁止** `pull_request_target`。
   不配置时 workflow 会以 `startup_failure` 结束（0 秒、无 job），日志提示
   “GitHub restricts `pull_request_target` on public repositories by default”。

   只为本文件放行两个事件（不要全局放开）：

   ```bash
   gh api -X POST repos/ArchoeraC/ArchoeraMvsync/actions/policies --input - <<'JSON'
   {
     "name": "Allow CLA workflow pull_request_target",
     "enforcement": "active",
     "conditions": {
       "workflow_path": {
         "include": [".github/workflows/cla.yml"],
         "exclude": []
       }
     },
     "rules": [
       {
         "type": "restrict_action_events",
         "parameters": {
           "allowed_events": ["pull_request_target", "issue_comment"]
         }
       }
     ]
   }
   JSON
   ```

   UI：Settings → Actions → General → Policies（`/settings/actions/rules`）→ 新建策略，
   workflow 路径填 `.github/workflows/cla.yml`，仅允许 `pull_request_target` 与
   `issue_comment`。已配置时跳过；调整用 `PUT /repos/{owner}/{repo}/actions/policies/{id}`。
2. **合并本改动**（`CLA.md` + workflow + 文档）；合并后 `main` 上才有可用的
   `pull_request_target` workflow。
3. **确认签名分支与签名文件**：下一次 PR 事件会自动创建 `cla-signatures` 与
   `signatures/version1/cla.json`。注意首次运行会**按设计失败一次**
   （`Committers of pull request ... have to sign the CLA`），因为它刚创建空账本；
   在该 PR 评论 `recheck` 后即可通过。也可先手动创建，避免首次失败：

   ```bash
   repo=ArchoeraC/ArchoeraMvsync
   sha=$(gh api "repos/$repo/git/ref/heads/main" --jq .object.sha)
   gh api -X POST "repos/$repo/git/refs" \
     -f ref=refs/heads/cla-signatures -f sha="$sha"
   gh api -X PUT "repos/$repo/contents/signatures/version1/cla.json" \
     -f branch=cla-signatures \
     -f message='chore(cla): 初始化 CLA 签名文件' \
     -f content="$(printf '{"signedContributors":[]}' | base64 | tr -d '\n')"
   ```

   `cla-signatures` **不得设为受保护分支**（机器人要直接提交签名文件）。
4. **必需检查（本仓库已配置）**：`protect-main` ruleset 已把 **`cla`** 与 `author-confirm`
   设为必需检查（2026-12-11）。新建 / 复刻仓库需按本步骤重做：仓库 Settings → Rules →
   Rulesets → `protect-main`（或实际 ruleset）→ Require status checks → 添加 **`cla`**；
   它与 `author-confirm` 相互独立，两者都要绿。
5. **存量贡献者**：`cla` 已生效；请按 §4 征集历史贡献者同意，并让他们在任一自己参与的 PR
   评论签署短语（或由维护者按 §5 补录）。未签署者的后续 PR 会被 `cla` 阻塞。
6. **验证**：新开一个测试 PR（或让机器人对已有 PR 运行一次），确认：
   - 机器人评论出现；
   - 评论签署短语后 `cla-signatures` 出现 JSON 记录；
   - PR 的 `cla` 检查变绿。

## 4. 存量贡献者（启用前）

本协议不影响已发布版本的使用者许可；它只补齐「贡献者 → 维护者」的授权凭证。
推荐流程：

1. 开一个置顶 Issue（例如「CLA v1.0 贡献者确认」），列出需要确认的账号与贡献范围；
2. 请对方在该 Issue 或自己参与过的 PR 中明确回复同意，并尽量在 PR 中补发签署短语，
   让机器人自动入账；
3. 无法通过 PR 签署的历史账号，可由维护者在 `cla-signatures` 分支手动追加记录
   （schema 见 §5），并在 Issue 中保留对方同意的原始链接；
4. **收齐同意后**再把 `cla` 设为必需检查。若在收齐前启用，历史 PR 的重新校验可能被
   阻塞，但不会影响已合并代码。

## 5. 签名账本格式

`signatures/version1/cla.json`（机器人自动维护，通常不要手改）：

```json
{
  "signedContributors": [
    {
      "name": "github-login",
      "id": 1234567,
      "comment_id": 987654321,
      "created_at": "2026-12-10T12:00:00Z",
      "repoId": 123456789,
      "pullRequestNo": 42
    }
  ]
}
```

- `id` 是 GitHub 数字用户 ID，跨改名稳定；机器人按 `id` 判重。
- 不要删除或重排既有记录；确需手工补录时保留全部字段，并在提交说明中注明依据。
- 签名文件在独立分支，`main` 的历史与发布产物不受影响。

## 6. 白名单

workflow 的 `allowlist` 当前包含：

- 维护者 / Code Owner：`BetaStudio2`、`1069137617`、`wlt743`、`Wgp1000`
- 机器人：`dependabot[bot]`、`github-actions[bot]`、`bot*`

调整白名单只改 `.github/workflows/cla.yml`，按仓库规则走 PR + Code Owner 审阅。
白名单成员无需签署，也不受 `cla` 检查阻塞。

## 7. 实体贡献

以公司 / 组织名义贡献时，使用官方实体版文本 [docs/cla-entity.md](cla-entity.md)：

1. 由授权代表填写并签署（电子签署或线下签署均可）；
2. 先通过 Issue 联系维护者确认签署与提交渠道，**不要在公开 Issue 粘贴签名文件或个人信息**；
3. 实体版生效后，该实体后续贡献无需个人重复签署；实体内的个人仍可按个人版签署。

个人贡献与实体贡献的边界见 [CLA.md §3(c)](../CLA.md#3-agreement)：员工贡献若由雇主拥有，
应让雇主批准个人协议或签署实体版。

## 8. 协议升级

- 对 Harmony 文本做**实质性**修改（授权范围、专利、担保、争议解决、出站许可选项等）时，
  提升版本号并在文本头部记录改动；例如新增 `CLA.md` 2.0 与 `signatures/version2/cla.json`，
  同时更新 workflow 的 `path-to-signatures` / `path-to-document`；
- 若升级 Harmony 模板版本，保留旧版原文链接与 CC BY 3.0 署名；
- 旧版本签名继续对旧贡献有效；新贡献按新版本重新签署；
- 仅修正错别字 / 链接等非实质修改，可保持版本号并在提交说明中注明。

## 9. 排障

| 现象 | 处理 |
|---|---|
| `CLA signing` 显示 `startup_failure`（0 秒、无 job） | 公开仓库默认拦截 `pull_request_target`：按 §3 步骤 1 配置窄 Actions 策略，或改用 GitHub App 型 CLA |
| PR 的 `cla` 一直红 | 确认评论作者是该 PR 的提交者；评论内容含签署短语；`git log` 的邮箱已绑定到 GitHub 账号；然后评论 `recheck` |
| 机器人没有评论 | 确认 workflow 已在默认分支；PR 来自 fork 时也应在**基仓库** Actions 里看到 `pull_request_target` 运行 |
| 签名分支不存在 / 写入失败 | 按 §3 手动创建 `cla-signatures`；确认它不是受保护分支，且 workflow 有 `contents: write` |
| `recheck` 后仍红 | 查看 `CLA signing` 运行日志；若签名已写入但检查未刷新，推送一个新提交触发 `synchronize` |
| 提交者显示 unknown | 提交邮箱未关联 GitHub 账号；让其在 GitHub 设置中绑定邮箱后再 `recheck` |
| 合并后无法评论 | 正常：`lock-pullrequest-aftermerge: true` 会在合并后锁定 PR 对话 |

## 10. 安全与边界

- workflow 使用 `pull_request_target`，但**不 checkout、不执行 PR 代码**，只经 GitHub API
  读写元数据；fork PR 无法借此读取仓库 Secret；
- 第三方 action 固定到 commit SHA（与仓库其余 workflow 一致）；
- 权限限定为 `contents/pull-requests/actions: write`，不涉及发布签名密钥；
- 机器人只记录 GitHub 登录名 / 用户 ID / 评论 ID / PR 编号 / 时间，不收集邮箱；
- `cla` 与 `author-confirm` 是两道独立门禁：前者证明授权，后者证明作者确认可合并；
- 法律文本改编自 Project Harmony 官方模板（CC BY 3.0），署名与改动说明保留在两个文本
  文件的头部注释与本节；模板本身不构成本项目的法律意见。
