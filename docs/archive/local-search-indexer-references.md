# 本地曲库索引器：外部实现参照调研

> 状态：**调研完成（2026-11-16）；结论已在 S2/S3 部分落地**（kind 桶序、单字 / 短查询门控、
> 字面精确度与邻近度、LRC 分层置信度）。文中 FTS5 / 旧实现仅作**外部参照**，本仓库现已不使用
> FTS5（T3.13b）。
> 关联：[local-search-recall-precision-audit.md](local-search-recall-precision-audit.md)（问题与量化）、
> [local-search-index-plan.md](local-search-index-plan.md)（架构与验收基线）、
> [licensing.md](licensing.md)、[acknowledgements.md](acknowledgements.md)。
> **本机参考克隆不入库**，位于 `SPlayer-Next/`。

## 0. 许可证红线（先读）

| 参考项目 | 许可证 | 本项目可借鉴范围 |
|---|---|---|
| `meilisearch` | 核心 MIT / 企业版 BUSL | 算法思想、参数值 |
| `navidrome` | GPL-3.0 | **仅思想与方法**，禁止移植代码 |
| `typesense` | GPL-3.0 | **仅思想与参数值**，禁止移植代码 |
| `fts5-cjk` | MIT | 可借鉴实现细节（仍建议自行实现） |
| `sqlite-better-trigram` | 公有领域 | 无限制 |

本项目为 **AGPL-3.0-or-later**。参照 GPL-3.0 项目遵循与
[rendering-reference-research.md](rendering-reference-research.md) 相同的约束：**只借鉴思想、方法与
参数结论**，**禁止逐行 / 逐段移植其代码**，**禁止照搬其标识符命名**（`CONTRIBUTING.md`「命名原创」，
自有符号统一 `era_` / 既有前缀）。克隆只作本机参照，**不入库、不入包**。

## 1. 参照仓库

| 仓库 | commit | 定位 |
|---|---|---|
| `navidrome/navidrome` | `2ae6def` | **最贴近**：音乐库 + SQLite FTS5 |
| `meilisearch/meilisearch` | `1b78265` | 排序规则流水线（分桶而非打分） |
| `typesense/typesense` | `208890d` | 查询降级参数（drop tokens） |
| `fts5-cjk`（`Ray0907`） | `79c52da` | CJK bigram 分词与单字取舍 |
| `sqlite-better-trigram`（`streetwriters`） | `851f99f` | trigram 短词处理 |

## 2. 采纳的机制（按性价比）

| # | 机制 | 来源与关键参数 | 用途 | 成本 |
|---|---|---|---|---|
| 0 | **CJK 直接关闭编辑距离纠错** | Typesense 对 `zh/ko/ja` locale 把 `field_num_typos = 0` | 自造的「CJK 删字 / 换位」与「汉字→拼音→前缀」链路是噪声来源；成熟引擎在 CJK 下直接关纠错 | 改 `SearchQuery`（`CjkVariants` 门控），无需重建 |
| 1 | **去中间字 unigram，单字改走 bigram 前缀** | `fts5-cjk` 默认 `unigram 0`：中间单字不建 token，首尾字符保留 | 根治「单字扫全库」；单字查询必须同步改为 `字*` 前缀 | 改 `Analyzer.AddCjkSegment` + `AnalyzerVersion` 递增 + 全量重建 |
| 2 | **`(token OR token*)`** | Navidrome：`exact ⊂ prefix`，OR 不增加命中但让 bm25 用更高 IDF 给精确词加分 | 零成本的精确 / 前缀分层 | 改查询编译，无需重建 |
| 3 | **查询退化判定** | Navidrome `ftsQueryDegraded`：剥离标点后所有有效 token ≤2 字符即判退化 | 判定「这个查询还有多少区分力」，退化时不许放宽到读音支 | 新增判定 + `CompileMatch` 前置检查 |
| 4 | **从末词往前丢 token（`Last`）** | Meilisearch `TermsMatchingStrategy::Last`（`cost = 1 + last_term_idx - term_idx`）、Typesense `drop_tokens_threshold = 1`（`DROP_TOKENS_THRESHOLD`） | 多词无命中时「少匹配一个词」而非「改读音」，且保证至少留 1 词（`res.pop()` 摘掉代价最高的一批） | 应用层循环，无需重建 |
| 5 | **精确优先短路** | Typesense `typo_tokens_threshold = 1`：精确命中 ≥1 条即不再放宽 | 我们是反的（主趟 0 命中就放宽到读音） | 改趟次判定，无需重建 |
| 6 | **按候选词数设闸** | Meilisearch `MAX_ONE_TYPO_COUNT = 150` / `MAX_TWO_TYPOS_COUNT = 50` / `MAX_PREFIX_COUNT = 1000` / `MAX_TOKEN_COUNT = 1000`；截断发生在派生阶段、按字典序遍历，**确定性** | `yu` 展开成 105 个拼音 term 时中止 | 改 `CompilePinyin`，无需重建 |
| 7 | **frequency 不参与相关性打分** | Typesense 单字段得分是位域分桶（`words_present / unique_words / cost / distance / exact_match / max_offset / synonym`），`frequency` 只用于 ART 遍历 | 我们 bm25 的 TF 项让长文本列（歌词）压过短列（标题） | 调 `Bm25Weights`（歌词权重降档），无需重建 |

附带采纳：Meilisearch 的**词长 → 允许错误数阶梯**（`DEFAULT_MIN_WORD_LEN_ONE_TYPO = 5` /
`DEFAULT_MIN_WORD_LEN_TWO_TYPOS = 9`；Typesense 更激进，`min_len_1typo = 4` / `min_len_2typo = 7`；
ES `Fuzziness.AUTO` 3 / 6）、**前缀只作用于末词**、**首字符错误算 2 个错误**
（Meilisearch `compute_derivations`：1 错且首字符不同直接划入 two-typo 集合）；以及 Lucene
`DirectSpellChecker` 的 `maxQueryFrequency = 0.01` / `minQueryLength = 4`、Bleve
`FuzzyQuery.prefix_length`（冻结前缀 → 短词天然不纠错）、pg_trgm 的「词级阈值 0.6 高于整串 0.3」
（越短的比较单元越需要更高门槛）。注意 5/9 与 4/7 这套阶梯**只适用于拉丁词**：中文拼音音节只有约
400 个，按字符数设阶梯没有意义（真实库实测见审计文档）。

## 3. 最重要的方向性结论

面对「多词查询命中不足」，三种放宽方向的安全性完全不同：

| 方向 | 例子 | 性质 | 谁在用 |
|---|---|---|---|
| **减词** | `夜 雨 恨` → `夜 AND 雨` | ✅ 仍是字面匹配，只是少了约束 | Meilisearch `Last` / Typesense drop tokens |
| **改读音** | `鬱` → `yu` | ❌ 换了维度，语义可能完全无关 | 我们原来的实现 |
| **返回空** | `鬱` → `[]` | ⚠️ 最严格但会误伤合法拼音检索（`qingtian`） | 简单但不可取 |

本仓库调研前只会第 2、3 种，缺最安全的第 1 种。另一个警示是「比参照更宽松」：Navidrome /
Meilisearch / Typesense 都不做 CJK 编辑距离纠错、不做汉字→拼音 / 首字母 / 英文释义检索，却都有
「多词降级（减词）」与「精确优先短路」——我们恰好相反：自造了前三项，缺了后两项。

## 4. 落地进度与预期修正

- §2 的机制**全部落地**：#0 读音支门控、#1 去中间字 unigram、#2 精确 / 前缀分层、#3 查询退化判定
  （单字按脚本分列）、#4 丢词降级、#5 / #6 拼音变体总预算与精确优先、#7 歌词列降权；详见审计文档
  §3.1–§3.9 与 `SearchQuery.cs` 常量。df 门控（Lucene `maxQueryFrequency` 一类）评估后不做。
- **#1 的预期修正**：`fts5-cjk` README 的「`cjk unigram 1` 体积 +44%」（11.7 → 18.3 → 26.3 MB）
  是 bigram → trigram / unigram 的横向对比，**不是**「去 unigram」的收益。真实实测（20k 首语料）
  v13 257 MB → v14 256 MB，**体积几乎不变**，收益在召回质量（单字词表 −20%），不在空间。
- 实施顺序（当时的判断）：第零步 #5 + #0（最小改动直击致命问题）→ 第零·五步列门控 → 第一步 #1
  （唯一需重建）→ 第二步 #2 + #3 + #7（零重建成本）→ 第三步 #4 + #5 + #6 作兜底与闸门。

> **红线**：任何改动前先固化 7 个生僻字（`鬱`/`籲`/`迌`/`龗`/`靐`/`驫`/`鸞`）与 3 个合法拼音查询
> （`qingtian`/`yewang`/`zhoujielun`）作为**双向回归向量**：前者必须显著收敛，后者必须不退化。

## 5. 未决问题

1. **单字查询的召回语义变化**：去 unigram 后 `爱*` 匹配「以爱开头的 bigram」而非「任何含爱的
   位置」，命中集合确实变了，需真实查询日志对比新旧结果集。
2. **`(token OR token*)` 在中文 bigram 上是否有意义**：bigram 本身二字符，前缀语义需实测。
3. **退化判定阈值**：Navidrome 用「所有 token ≤2 字符」，中文场景需重新校准。
4. **是否引入 trigram**：`fts5-cjk` 数据显示 trigram 体积最大（27.7 MB）且 2 字查询完全失效，
   对中文曲库不划算。
5. **丢词方向**：Meilisearch 默认从末词往前丢，但中文「歌手 歌名」的末词恰恰是歌名（后续审计
   §22 已改为按脚本 / 字段亲和度定方向）。
6. **拼音检索的保留形式**：三个参照项目都没有汉字→拼音检索，但真实日志里有 `qingtian` /
   `zhoujielun`。合理折中是「拉丁输入走拼音检索、汉字单字不走拼音支」（已按此落地）。
7. **是否照 Typesense 关闭 CJK 纠错**：本地曲库用户打错字是真实场景（`孤勇者` → `孤永者`），
   分层做法是「允许换位但不允许删字」（删字会退化为单字）。
