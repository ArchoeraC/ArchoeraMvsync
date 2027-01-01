# CLA 签署流程（维护者与贡献者指南）
> 法律文本：[CLA.md](../CLA.md)（个人）与 [cla-entity.md](cla-entity.md)（实体），取自 **Project Harmony** 官方模板 v1.0（CC BY 3.0），选 **Section 2.3 Option One**（出站许可 = AGPL-3.0-or-later）。授权背景见 [licensing.md §2.1](licensing.md#21-贡献者授权contributor-license-grant)。本文是操作与排障说明，不构成法律意见。

## 0. 文本来源与许可边界
- **来源**：Harmony Individual / Entity CLA v1.0（<https://www.harmonyagreements.org/docs/ha-cla-i-v1.pdf>、<https://www.harmonyagreements.org/docs/ha-cla-e-v1.pdf>），CC BY 3.0；仅填入项目方/项目名、提交说明与媒体许可占位符，选 Option One 并删除 Option Two–Five，实质条款未改写（改动见两个文本文件的头部注释）。
- **不是著作权转让**：两份文本都是 Copyright License，贡献者保留著作权。**AGPL 关系**：CLA 是「贡献者 → 维护者」的入站授权，不改使用者权利；出站许可始终是 AGPL-3.0-or-later，Option One 限定只能按提交日项目许可再许可，不开启闭源/专有路径。AGPL 不强制 CLA，本仓库采用它只是为了留下可核验的授权记录。
- 如需双许可（Option Five 或列出专有许可的 Option Two），必须同步修改「不提供闭源商业授权」的公开声明并重新许可评审；当前**不启用**。§6.1 管辖法律保持官方占位符 `[JURISDICTION]`（不预设法域）。

## 1. 组成
个人贡献者法律文本 [`CLA.md`](../CLA.md)（Harmony Individual CLA v1.0，Option One）；实体（公司/组织）法律文本 [`docs/cla-entity.md`](cla-entity.md)（Harmony Entity CLA v1.0，Option One）；机器人 [`.github/workflows/cla.yml`](../.github/workflows/cla.yml)（核验提交者、生成提示、记录签名、维护 `cla` 检查）；签名账本 `cla-signatures` 分支的 `signatures/version1/cla.json`（按 GitHub 账号记录，不写入 `main`）；PR 模板 / CONTRIBUTING §1 为对贡献者的入口说明。

机器人用 [CLA Assistant Lite](https://github.com/contributor-assistant/github-action)（Apache-2.0，pin 到 commit SHA）；签名存在本仓库独立分支，**不需要额外 PAT / Secret**，只用内置 `GITHUB_TOKEN`。

## 2. 贡献者如何签署
1. 打开任意 PR，机器人会发带签署短语的提示评论；在该 PR 评论（英文短语，不区分大小写，允许首尾空白）：

   ```text
   I have read the CLA Document and I hereby sign the CLA
   ```

2. 机器人写入 `cla-signatures` 分支并把该 PR 的 `cla` 检查置绿；同一账号只需签署一次，检查未刷新时评论 `recheck` 重新触发。签署按**账号**而非按 PR：多提交者的 PR，每位提交者都要各自签署（白名单除外）。

## 3. 维护者启用清单（首次）
1. **配置窄 Actions 策略（必须）**：公开仓库默认禁止 `pull_request_target`，不配置会让 workflow 以 `startup_failure` 结束（0 秒、无 job）。只为本 workflow 放行 `pull_request_target` 与 `issue_comment`，不要全局放开：

   ```bash
   gh api -X POST repos/ArchoeraC/ArchoeraMvsync/actions/policies --input - <<'JSON'
   {
     "name": "Allow CLA workflow pull_request_target",
     "enforcement": "active",
     "conditions": { "workflow_path": { "include": [".github/workflows/cla.yml"], "exclude": [] } },
     "rules": [ { "type": "restrict_action_events",
                  "parameters": { "allowed_events": ["pull_request_target", "issue_comment"] } } ]
   }
   JSON
   ```

   UI 等价路径：Settings → Actions → General → Policies（`/settings/actions/rules`）。调整用 `PUT /repos/{owner}/{repo}/actions/policies/{id}`。
2. **合并本改动**（`CLA.md` + workflow + 文档）：合并后 `main` 上才有可用的 `pull_request_target` workflow。
3. **确认签名分支与签名文件**：下一次 PR 事件会自动创建；首次运行会**按设计失败一次**（空账本），在该 PR 评论 `recheck` 即可。也可先手动创建：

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
4. **必需检查（本仓库已配置）**：`protect-main` ruleset 已把 **`cla`** 与 `author-confirm` 设为必需检查；新建/复刻仓库需在 Settings → Rules → Rulesets → `protect-main` 重做，两者相互独立且都要绿。
5. **存量贡献者**：按 §4 征集同意（未签署者的后续 PR 会被 `cla` 阻塞）。
6. **验证**：新开测试 PR，确认机器人评论出现、评论后 `cla-signatures` 出现 JSON 记录、`cla` 检查变绿。

## 4. 存量贡献者（启用前）
本协议不影响已发布版本的使用者许可，只补齐「贡献者 → 维护者」的授权凭证。

1. 开置顶 Issue（如「CLA v1.0 贡献者确认」），列出需确认的账号与贡献范围；请对方在该 Issue 或自己参与过的 PR 中明确回复同意，并尽量在 PR 补发签署短语让机器人入账。
2. 无法通过 PR 签署的历史账号，可由维护者在 `cla-signatures` 手动追加记录（schema 见 §5），并在 Issue 保留同意的原始链接；**收齐同意后**再把 `cla` 设为必需检查（收齐前启用只影响历史 PR 重新校验，不影响已合并代码）。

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
- 签名文件在独立分支，`main` 历史与发布产物不受影响。

## 6. 白名单
- 维护者 / Code Owner：`BetaStudio2`、`1069137617`、`wlt743`、`Wgp1000`
- 机器人：`dependabot[bot]`、`github-actions[bot]`、`bot*`

调整只改 `.github/workflows/cla.yml`（走 PR + Code Owner 审阅）；白名单成员无需签署，也不受 `cla` 阻塞。

## 7. 实体贡献
1. 由授权代表填写并签署官方实体版 [docs/cla-entity.md](cla-entity.md)（电子或线下均可）；先通过 Issue 联系维护者确认签署与提交渠道，**不要在公开 Issue 粘贴签名文件或个人信息**。
2. 实体版生效后，该实体后续贡献无需个人重复签署；实体内的个人仍可按个人版签署。个人与实体边界见 [CLA.md §3(c)](../CLA.md#3-agreement)：员工贡献若由雇主拥有，应让雇主批准个人协议或签署实体版。

## 8. 协议升级
- 对 Harmony 文本做**实质性**修改（授权范围、专利、担保、争议解决、出站许可选项）时提升版本号并记录改动：如新增 `CLA.md` 2.0 与 `signatures/version2/cla.json`，同步更新 workflow 的 `path-to-signatures` / `path-to-document`；升级 Harmony 模板时保留旧版原文链接与 CC BY 3.0 署名。
- 旧签名对旧贡献继续有效，新贡献按新版本重新签署；非实质修改（错别字/链接）可保持版本号并在提交说明中注明。

## 9. 排障
- `CLA signing` 显示 `startup_failure`（0 秒、无 job）→ 公开仓库默认拦截 `pull_request_target`：按 §3 步骤 1 配置窄策略，或改用 GitHub App 型 CLA。
- PR 的 `cla` 一直红 → 确认评论作者是该 PR 提交者、评论含签署短语、`git log` 邮箱已绑定账号，然后评论 `recheck`；`recheck` 后仍红 → 看 `CLA signing` 日志，签名已写入但检查未刷新时推一个新提交触发 `synchronize`；提交者显示 unknown → 提交邮箱未关联 GitHub 账号，绑定后再 `recheck`。
- 机器人没有评论 → 确认 workflow 已在默认分支，fork PR 应在**基仓库** Actions 里看到 `pull_request_target` 运行；签名分支不存在 / 写入失败 → 按 §3 手动创建 `cla-signatures`，确认它不是受保护分支且 workflow 有 `contents: write`；合并后无法评论属正常（`lock-pullrequest-aftermerge: true` 会在合并后锁定 PR 对话）。

## 10. 安全与边界
- workflow 用 `pull_request_target`，但**不 checkout、不执行 PR 代码**，只经 GitHub API 读写元数据；fork PR 无法借此读取 Secret。第三方 action 固定到 commit SHA；权限限定 `contents/pull-requests/actions: write`，不涉及发布签名密钥；只记录 GitHub 登录名 / 用户 ID / 评论 ID / PR 编号 / 时间，不收集邮箱。
- `cla` 与 `author-confirm` 是两道独立门禁：前者证明授权，后者证明作者确认可合并；法律文本改编自 Project Harmony 官方模板（CC BY 3.0），署名与改动说明保留在文本文件头部注释与本节。
