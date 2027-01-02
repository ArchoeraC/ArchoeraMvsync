# 本地曲库索引器与搜索层重写方案（S0–S4 已实施）

> **状态（2026-11-26）**：S0–S4 全部落地。生产索引只写 EraStore（`search.era/`），v7 / FTS5 的存储与写入器已整体删除（T3.13b）；查询路径为 `SearchSession → EraQueryPlan`（bitset 召回 + 预计算 tf + 固定大小 top-k）；**T3.14 七项门禁 7/7 通过**——30k 语料 p50 7.7–9.6 ms / p95 28.5–32.3 ms / `rss_query` 56.5–58.7 MB / `open` 3.94 ms / 首查 1.39 ms / `rss_peak_build` 142 MB / `bytes_per_track` 0.60×。逐轮实测、环境与复现命令见 **`docs/local-search-indexer-t314-gate.md`**。
>
> **2026-11-27**：O11/O12 倒排块紧凑化落地（5k 实测 Postings −2.46%、文件 −0.476%，qbench 37 题逐题一致；旧索引仍可读，`index_format` 不变）。
> **2026-12-02**：EraStore 物理格式升到 **v2**（Header / Manifest 标识方案），`index_format = 2`，v1 索引作废并全量重建。
>
> 本文保留**设计动机与决策记录**；"现状"以带日期的落地进度与 gate 文档为准，正文中 v7 / FTS5 段落属历史背景。本文只回答两个问题：① 现有索引 / 搜索逻辑为什么"不够好"（结构性原因，不是 bug 清单）；② 直接重构（不再对外移植）时，怎样组织成**可组合、可替换、可演进**的方案层，并把索引器 / 搜索逻辑**尽可能全部收进 .NET**。
>
> **范围与前提**：只改 `ArchoeraMvsync` 本体（`app/core/indexer/` + `app/lib/services/search/`），不做跨仓库移植；同一角色允许存在多个算法实现，由显式「搜索方案（scheme）」挑选组合；Dart 只保留 UI、IO 与 FFI 组装，召回 / 匹配 / 排序 / 高亮 / 分页 / 归因全部在 .NET。
>
> **数字口径**：分 **实测**（标了语料规模，如 30k 曲 bench）、**外推**（明确写"外推"）、**待校准**（初版默认值）三类；"待校准"不构成承诺或验收线。
>
> 关联文档（本文不重复其参数表，只引用结论）：[local-search-index-plan.md](local-search-index-plan.md)（原始架构与验收预算）、[local-search-recall-precision-audit.md](local-search-recall-precision-audit.md)（问题台账）、[local-search-indexer-references.md](local-search-indexer-references.md)（外部参照与方向性结论）、[cross-lingual-search-upgrade-plan.md](cross-lingual-search-upgrade-plan.md)（跨语言灰度 T1/T2）。

---

## 0. 结论先行

现在的实现**不是设计坏了，而是长歪了**：一个正确的初始设计（FTS5 + 预分词 + 六趟兜底）被 23 批补丁按"发现一个症状 → 加一个全局常量 → 全量重建"打成了按语料分布的补丁堆：

- **12 个 FTS 列里有 5 个是纯派生列**，其中拼音列占索引体积 **36%**（30k 实测 382.5 MiB，无拼音列 243.5 MiB），让查询慢 **6.46×**（pooled P50 4.7 → 30.2 ms），单条 `wan` P50 70 ms；
- **查询层是字符串编译器 + 20 多个全局常量**，靠"命中数 < `MinExact`"决定语义，同一份代码在 400 首合成库和 48,759 首真实库上表现相反；
- **排序不是排序，是合并顺序 + 单池 bm25**，弱信号（首字母）与强信号（歌名精确）同池竞争；
- **逻辑分居两层**：召回 / 排序在 C#，拼音区间高亮、脚本判定、歌词片段截取在 Dart，改口径要两边同改且无跨层契约测试；
- 每加一个召回维度 = 加一列 + 抬 `SchemaVersion` + 全量重建（v2→v7 已重建 5 次，30k 全量 109s）。

重写主张压成两句：

> **第一句：把"匹配类型（match kind）"从隐含在列权重和趟次顺序里的东西，变成查询期一等公民的证据（evidence）；索引只负责候选召回，排序在索引之外按显式桶（bucket）决定。**
> **第二句：把"用哪些算法、按什么顺序组合"抽成可命名的搜索方案（scheme）；每个算法角色（分词 / 读音 / 匹配 / 排序 / 后处理）都可以有多个实现，方案层只做组合与能力协商——新增算法不改核心，降级方案只换名字。**

具体拆成九个可独立验收的改动：

- 版本拆维（normalizer / tokenizer / schema / scheme 各自独立），不再"改个阈值也全量重建"；存储层换成自研 **EraStore**（字面 / 读音是不同字段族，元数据原文进 DocStore，可校验 / 可解释 / 可高亮）；查询层从"六趟 + 短路"改为**声明式查询计划**（编译期决定放宽路径，不看命中数）；排序从"单池 bm25"改为**分桶字典序**（kind → 覆盖度 → 字段 → 精确度 → 邻近度 → bm25 → 稳定键）。
- 新增**方案层（scheme）+ 算法注册表**（算法可替换、方案可并存、能力不满足可降级）；每条命中带 `explain`（含高亮区间），让"为什么搜出这首"可回答，也让回归测试有断言对象。
- **逻辑下沉 .NET**（召回 / 排序 / 高亮 / 片段 / 分页 / 陈旧 id 过滤 / 归因全部搬进索引器，Dart 只发请求、画界面）；**硬指标**相对现状索引占用更低、启动更快、查询更快（§8 逐项比值门禁）；**存储层自研已定**——EraStore = 不可变段 + 前编码词典 + 块压缩倒排 + 提交槽，SQLite 只用于只读 `library.db`（§3.3.0）。

迁移**分五步（S0–S4，含 S2.5 / S2.7 两个并行子阶段）**，其中 **S1 必须是行为完全等价的重构**（逐条 top-k 字节一致），否则不进入 S2——在没有等价基线的状态下改语义，永远说不清"变好还是变坏"。

---

## 1. 现状盘点（本项目）

**1.1 一份实现，逻辑被切成两层**：`app/core/indexer`（C#）承担分析 / 索引 / 召回 / bm25 / 多趟合并；Dart 侧 `search_index.dart`（组装请求 + 持有 `kSearchIndexRankLimit` 等语义参数）、`search_highlight*.dart`（复刻 C# 的拼音与脚本规则）、`search_lyric_snippet.dart`、`script_ranges.dart`（与 C# `ScriptRanges` 重复）、`query_log.dart`（归因字段由 C# 产出、聚合在 Dart）。结论：**不是"要移植"，而是本来就散**——凡属"搜索语义"的全部下沉 .NET，Dart 只保留"把用户意图变成请求、把结果画出来"。**1.2 索引：派生视图被当成独立字段**：12 列里 `pinyin_meta_tok` / `pinyin_lyrics_tok` / `initials_meta_tok` / `initials_lyrics_tok` / `reading_meta_tok` 是派生列；后果是体积 +139 MiB（36%）、延迟 6.46×、派生列与原文列**没有位置对齐**（"命中第几个词 / 哪一段"不可知）、每加维度即重建（`optimize` 另加 4.5–13s 且与脏曲数无关）。

**1.3 查询：字符串编译器 + 全局常量**：`SearchQuery.cs` 里 `MinInitialsBranchLength=2` / `MinInitialsPrefixLength=2` / `MinPrefixTokenLength=3` / `MinCjkFuzzyLength=3` / `MinFuzzyWordLength=3` / `MinCrossLingualCjkLength=2` / `DefaultMaxFuzzyVariants=500` / `DefaultMaxPinyinVariants=16` / `MaxPinyinVariantsPerSyllable=4` / `MaxExactTermsPerVariant=32` / `MaxCjkQueryLength=64` / `ReadingBranchMinCjkLength=2` / `PairExactWithPrefix=true` / `AllowDropTokens=true` / `RequireMetadataForSingleChar=true` / `FirstCharTypoCostsTwo=true`——问题不在"有常量"，而在**这些常量是绝对数字而不是相对量**，同一个 `MinExact=1` 在合成库表现为"一命中就停"、在真实库表现为"零命中就无限放宽"。**1.4 趟次短路 + 单池 bm25 ＝ 语义由"命中数"决定**：执行顺序为 主趟(词法 OR 拼音 OR 首字母) → 丢词 → 拼音宽松 → 读音 → 跨语言 → 模糊 → 中文容错，每步都以 `result.Count < MinExact` 为门；三个结构性缺陷是 ① **短路悖论**（主趟有 1 条弱命中就停，0 条则一路放宽）② **跨趟不可比**（每趟各自 `ORDER BY bm25 LIMIT` 再按趟次合并，词法第 100 名排在拼音第 1 名之前）③ **同池竞争**（`initials_meta=2.0`、`pinyin_meta=2.0`、`title=4.0` 在同一 bm25 里算，信号强度被交给语料统计）。

**1.5 增量与并发口径不清**：脏集判定用 `file_mtime` + 侧车 `(mtime,size)`（内容变了但 mtime 没变 → 旧词元永久残留）；读连接单只读会话 + 静态锁，无世代（`gen`）失效；缓存失效靠手动 `CloseCached()`，重建 / 增量后容易忘。对应动作：用**内容指纹 `rev`** 替代 mtime（§3.8），缓存键纳入 `gen` + `scheme` 并给显式失效入口。**1.6 评测只覆盖"该找到的"**：`qbench/QueryEval` 的金标准是"曲库文本字面包含查询串"，对 bigram 方案是循环论证——奖励多召回、惩罚不了乱召回，也无法评测跨语言 / 容错 / 分层排序。

---

## 2. 重写要守住的东西

### 2.1 红线（不做例外）

- **存储层自研且单一**：`IIndexStore` 接口下只有 **EraStore** 一个实现；不做运行时切换、不做第二后端（ADR-1 / ADR-13）；WAND / 复杂打分不实现（桶序 + 固定堆足够），但迭代器接口允许将来加。**不引入外部服务 / 模型 / 向量**：桌面端不内嵌 Meilisearch，纯规则、离线表。**不靠调 `limit` 降噪**：`limit` 只影响取多少条，不改变命中集合与相对顺序。**不复制 GPL 代码**：Typesense / Navidrome / Groonga 只借参数与规则，独立实现。
- **索引只由 indexer 写**，查询侧只读；索引文件可随时删除重建。**资源只能更省**：`bytes_per_track` / `open` / `first_query` / `P50` / `P95` / 构建与查询 RSS 必须**严格优于**现状（§8 比值门禁，任一不达标不合并）。
- **搜索语义只允许存在一份**：召回 / 匹配 / 排序 / 高亮 / 片段 / 分页 / 陈旧过滤 / 归因全部在 `app/core/indexer`；Dart 不得再实现同类算法（含"为了省一次 FFI 而在 Dart 里算"）。

### 2.2 内部契约：可以整体换，但要成对升级

Dart 与 C# 是同一个安装包里的两层，没有第三方调用方——所以 `indexer_*` 的签名、JSON 结构、请求形状都可以整体替换，不必为兼容旧客户端保留 `minExact` / `candidateCap` / `fuzzy` 这类语义已过时的字段。

| 契约 | 现状 | 重写后的处理 |
|---|---|---|
| `indexer_*` C 符号 | 已稳定 | **直接删除**，只保留 `era_search_*`（见 §2.2.1 / 附录 D）；payload 换代 `api: 2` |
| 12 列列序 = bm25 权重序 | 注释里写"冻结" | 内部实现细节，不再是契约；EraStore 直接换格式 |
| `DocStore.track_id` = scanner `tracks.id` | 跨模块键 | **保留**（与 scanner 的唯一耦合点） |
| `passes` 诊断字段 | Dart 侧已消费 | v2 删除，由 `explain` / `trace` 取代 |
| 版本锚 | 不等即全量重建 | 拆成 `index_format` / `normalizer` / `tokenizer` / `scheme` / `data_pack` 多锚 |

**成对升级规则**（替代"只追加"）：

1. 同一安装包里 Dart 与 native **必须同版本**；打包脚本把两者版本号绑在一起，启动时用 `era_search_api_version()` 握手，不一致直接降级 `LIKE` 并报错（不允许"猜着用"）。
2. **不复古**：不存在 `api:1` 兼容路径，不存在旧符号 wrapper，不存在"先双实现再删"。旧版本 App 配旧 native，交错组合直接拒绝。
3. 载荷换代必须附**契约测试**：请求 / 响应 JSON Schema + golden 请求（含错误分支）。
4. 只有 `track_id` 语义与 `library.db` 的列是**真契约**；其余都可随重构消失。

> **新增契约：能力声明（capabilities）**。索引写入时把"这份索引具备哪些能力"写进元数据（`surface_text` / `phonetic_meta` / `phonetic_lyrics` / `readings` / `initials_bigram` …）；方案声明"我要求哪些能力"。交集不足时引擎**自动挑选降级方案**，而不是运行到一半才发现某一列不存在。

#### 2.2.1 C ABI v2 形态（替代"每次传路径"的旧形态）

旧形态 `indexer_query(index_path, request_json, ...)` 每次调用都传路径、依赖内部静态缓存、生命周期靠 `indexer_query_close()` 隐式管理。v2 改为**显式句柄**，完整签名、选项、进度、返回值与 payload 见**附录 D**（D.1 ABI / D.2 请求 / D.3 响应 / D.4 错误 / D.5 游标 / D.6 健康与进度）。要点：

- 查询句柄：`era_search_api_version` / `era_search_open` / `era_search_run` / `era_search_free` / `era_search_close`；降级检索 `era_search_fallback`（同样在 .NET，参数化 LIKE）；诊断 `era_search_health`；装饰 `era_search_decorate`（按页补高亮 / 片段，不重跑排名）。
- 构建任务：`era_index_start` / `era_index_wait`（0=完成 2=超时）/ `era_index_cancel`（幂等，已提交批次保留）/ `era_index_free`。
- 好处：生命周期显式（重建前先 `close`）；句柄可并发（只读查询句柄与写句柄分离）；路径 / 方案 / 能力协商只在 `open` 时做一次；测试可注入。
- 迁移方式：**一次性替换**——加 `era_search_*`，同时删除全部 `indexer_*` 符号；Dart 同 PR 切换，打包脚本 / 校验 / 文档中的旧符号一并改。不留 wrapper、不留别名。
- 落地实况：符号替换已完成（`nm -D` 只剩 `era_*`）；句柄生命周期为 `open` / `run` / `close`；per-handle 缓存分片归 S3（此前共享 `SearchSession` 进程级缓存）。

---

## 3. 目标架构

### 3.1 总览：六层 + 一个薄边界

```text
1 归一化层      Normalize(text) → 归一形；纯函数，带 normalizer_version
2 文档模型层    Doc{fields, layers} → Unit[field, seg] → Token{surface, reading, initials, pos}
3 物理索引层    EraStore：单文件 + 不可变段 + 前编码词典 + 块压缩倒排
                field_id 命名空间：字面 / 元数据读音 / 歌词读音 / 读音表；接口 IIndexStore，唯一实现
4 方案层        scheme = 选哪些实现 + 顺序 + 策略 + 能力；能力不足沿 degradeTo 降级
5 查询计划层    Query → Term[] → Plan{steps, budget, minMatch}；纯函数，放宽顺序编译期决定
6 决策层        Evidence{kind, field, term, coverage} → Ranker → top-k + explain / highlight
        ▲ era_search_run / era_search_open（C ABI）
Dart（只做 UI / IO）  组装请求 → 调用 FFI → 渲染；不算高亮 / 片段 / 脚本 / 分页
```

**关键边界**：第 4 层只做"组合"，算法都在注册表里可单独测 / 单独换；第 5 层 `Compile` 不接触存储（df 由 `IndexStatsSnapshot` 注入，≤10 次词典二分），第 6 层不接触存储查询（只吃 evidence + 候选）；Dart 与 .NET 之间只有 JSON + C ABI，**任何一层算法都不允许在 Dart 里复刻**。

### 3.2 第 1 层：归一化（保留语义，收口为单源）

现状（兼容折叠 + 去音符号 + 异体字 + 繁简 + 脚本切分）已做得不错，改三件事：**单一来源**（`data/*.tsv` 打成带校验和的版本化数据包，C# 独占读取；Dart 不再读表、不再算拼音）、**版本拆分**（`normalizer_version` / `tokenizer_version` 分开）、**可回溯日志**（调试模式记录"原串 → 归一串 → 词元"）。

**归一化管道（顺序即契约，任何调整算语义变更）**：

| # | 步骤 | 输入 → 输出 | 边界 | 影响版本 |
|---|---|---|---|---|
| 1 | 逐码点兼容分解（`nfkc.tsv`，NFKD 语义） | `ﬁ`→`fi`、`①`→`1`、全角→半角 | 表未覆盖原样保留；孤立代理→`U+FFFD`；**不重组** | `normalizer_version` |
| 2 | 小写 | `Locale.ROOT` / `ToLowerInvariant` | `İ` → `i` + `U+0307`，下一步去掉 | `normalizer_version` |
| 3 | 去音符号折叠 | `é/ü/ñ/ā`→ASCII 基字母；组合音标丢弃 | `ł/ø/đ/ß` 无规范分解，原样 | `normalizer_version` |
| 4 | 异体字补齐 | 日文新字体→简体（`鉄→铁`） | 只补繁简词库未覆盖的字符 | `normalizer_version` |
| 5 | 繁转简 | ToolGood 词级转换 | 一次整串调用，不逐字 | `normalizer_version` |
| 6 | 脚本切分 | Han / Kana / Hangul / Latin / Digit 连续成段 | 标点空白为分隔符丢弃；混合脚本按段切开 | `tokenizer_version` |
| 7 | 段内切词 | Han/Kana/Hangul：bigram + 首尾 unigram；Latin/Digit：整词 | 单字段→单 unigram；空段丢弃 | `tokenizer_version` |
| 8 | 派生视图 | 拼音（逐字）/ 首字母（bigram）/ 罗马字（bigram） | 段内有字不产读音→**整段不产读音**（不产错位数据） | `tokenizer_version` |

两条常被忽略的约束：**`Normalize` 必须幂等**（`Normalize(Normalize(x)) == Normalize(x)`，进单测）；**索引侧与查询侧必须调用同一个函数**（现状 `AnalyzeQuery` 与 `Analyze` 共用 `AnalyzeCore`，这一点保留）。

**数据包**：`app/core/indexer/data/` 下的 `manifest.json`（`{name, version, sha256, source, license}`）+ `nfkc.tsv` / `accent_fold.tsv` / `variant_fold.tsv` / `kana_romaji.tsv` / `ja_readings.tsv` / `def_hanzi2en.tsv` / `def_en2hanzi.tsv`（S4 后由策展表替代）；生成脚本在 `app/core/indexer/tools/gen_tables/`。**构建期**校验每个文件 `sha256` 并把 `DATA_PACK_ID`（manifest 哈希）写进索引；**运行期只比对 `DATA_PACK_ID`**（O(1)），全量校验只放在设置页「校验数据」。不一致时拒绝启用索引，不静默沿用旧表。

**表结构（每张表固定语义、固定列数）**：`nfkc.tsv` = `src \t dst_seq`（`src` 单码点，`dst_seq` 1–3 码点，NFKD 不重组）；`accent_fold.tsv` / `variant_fold.tsv` = `src \t dst`（单码点→单码点）；`kana_romaji.tsv` = `kana \t romaji`（允许多字符键，运行时最长匹配）；`ja_readings.tsv` = `kanji \t reading;reading`（多读音 `;` 分隔）。码点统一写 `U+XXXX` / `U+XXXXX`，多码点输出空格分隔。

**为什么用 NFKD 而不是完整 NFKC**：检索只需要"两侧同一个稳定形"，不需要组合回 NFC——不依赖运行时 Unicode 版本（否则 .NET/ICU 升级会悄悄改变归一结果），表可完全由 `data_pack_id` 锁定；展示始终用原文。

**冲突、闭包与幂等（生成期解决，运行期只做一次查表）**：同一码点在 `accent_fold` 与 `variant_fold` 同时出现 → **拒绝生成**（人工决定归属）；`variant_fold` 的链（A→B、B→C）生成期压平；`nfkc` 输出又以自身为源 → 生成期求闭包，运行期最多 2 轮，超过判表损坏；`dst` 为大写 / 空 / 含空白或控制字符 → 拒绝；同一 `src` 重复 → 拒绝（后写不覆盖）。**幂等是硬门禁**：生成期对全表检查 `Normalize(dst) == dst`；运行期单测覆盖 BMP 全量 + 10 万随机 astral 码点 + 组合音标串。

**运行时实现**：ASCII 且无大写走快路径原样返回；NFKD 最多两轮收敛；表加载为只读字典（BMP 数组直查，astral 走字典），多码点输出写入 `Span<char>` 缓冲；目标：50k 构建时归一化占比 <10%，单查询（≤200 码点）<20µs；不做正则、不逐字 `string.Replace`、热路径不用 LINQ。**语义边界**：兼容折叠会合并视觉相近但语义不同的串（检索有意为之，非安全边界，展示 / 导出始终用原文）；不把 Cyrillic / Greek 折叠成拉丁（homoglyph 不在本层处理）；繁转简是词级转换。

### 3.3 第 2–3 层：文档模型与物理索引（重写的核心）

现状是"一个字段 → 一个列 → 一串空格分隔 token"，丢失三样东西：**段落在字段内的下标、派生视图与原文的对齐、可校验的原文**。目标模型：

```text
Doc   { trackId, rev, fields: [Field{kind, text}], layers: [Layer{kind, confidence}] }
Unit  = (field_kind, seg_ord)              // 字段内的一个语义段（一句歌词 / 一个标题段）
Token = (surface, reading, initials, pos)  // 同一位置的三视图
```

落地时**不必真的建 unit 表**，只需在写入时保证三个视图**同源同序**：字面 `晴天 / 晴 / 天`（bigram + 首尾 unigram）；读音 `pinyin = "qing tian"`（段内字符序对齐，第 i 个音节 ↔ 第 i 个字）；首字母 `initials = "qt"`（≥2 字时改字符 bigram，如 `xzq → "xz zq"`，不出 unigram）。强约束：**段内只要有一个字不产读音，整段就不产读音**（不做"发占位音节"——分词器会把标点类占位符当分隔符丢掉，占位不可靠），并把该段 `reading_complete=0` 记进 `Stats` 供诊断。于是"命中了第几个词"退化成"读音串里第几个音节"，可用 `PhraseIter`（同段内相邻）精确表达。

#### 3.3.0 存储引擎：EraStore（自研，已定）

**决定**：搜索索引不再使用 SQLite / FTS5，改为自研 **EraStore**（ADR-1）。理由不是"想自己造"，而是三条硬约束只有自研能同时满足：

1. **体积上限**：FTS5 的 4KB 页、b-tree、freelist 决定了下限；同内容下 EraStore v1 预期 **0.55–0.75×**，编码优化后 **0.45–0.60×**。
2. **启动上限**：SQLite 打开要建连接 / 读 schema / 页缓存；EraStore 只读 Header + 提交槽 + Manifest，O(1)。
3. **能力可控**：`detail` / `contentless` / 列过滤语法把能力写死在引擎里；EraStore 的能力由字段族与词条内容显式决定。

`library.db` 仍由 scanner 用 SQLite 持有（跨模块契约），但**搜索索引与搜索查询都不经过 SQLite**。

**设计原则**：**只读路径零解析**（打开只读固定 3 处；查询只做"词典二分 + 倒排解码"，没有通用解析器）；**写路径只追加**（段不可变；更新 = 新 doc + tombstone；合并才重写）；**能力显式化**（`capabilities` 由段头 / 字段族 / 词条内容推导）；**每一字节可归因**（体积报告能拆到词典 / 倒排 / 位置 / DocStore / 统计 / 墓碑）。

**为什么不用现成引擎**：SQLite FTS5——体积 / 启动下限被页与 b-tree 锁死，`detail=none` 直接禁用短语，能力不可组合；LMDB / RocksDB + 自研倒排——两套语义、两套故障模型，KV 层解决不了倒排压缩与块跳过；现成搜索引擎（Tantivy 等）——引入另一套排序 / 格式 / 版本策略，与"逻辑收进 .NET、能力可解释"冲突。**不做的**：不做通用数据库、不支持 SQL、不支持任意 schema；它就是"音乐搜索专用存储"。

#### 3.3.0.1 文件、段与提交

**目录结构**（每个世代一个文件，`CURRENT` 是唯一可替换的小指针）：

```text
search/
├─ CURRENT                 # "search-7.eraindex\n"；原子替换
├─ search-7.eraindex       # 当前世代（只追加）
├─ search-6.eraindex       # 上一世代（宽限期后删除）
└─ .write.lock             # 写者排它锁
```

**文件结构**（偏移单位：字节）：

| 区 | 偏移 | 大小 | 内容 |
|---|---|---|---|
| Header | 0 | 64 | magic、format、flags、header_size、file_uuid、created_ms、格式/来源标识字段、CRC32C |
| CommitSlot[0] | 64 | 32 | `{gen, manifest_off, manifest_len, manifest_crc, slot_seq, reserved}` |
| CommitSlot[1] | 96 | 32 | 同上；两槽交替写 |
| 数据区 | 128 | … | 段（DocStore / Dict / Postings / Positions / Stats / Tombs） |
| Manifest | 尾部 | ≤64 KB | UTF-8 JSON：段列表、版本锚、能力、`gen`、`origin`/`license`、统计摘要 |

- **标识方案（v2 起）**：Header 与 Manifest 写入格式 / 来源 / 许可标识及标识方案版本；默认静默跳过，**不参与打开判定**。`era-index header --check-license` 仅展示并警告，不拒绝读取、不改变退出码。字段值以 `EraStore/Format.cs` / `Manifest.cs` 为准；方案出处与再分发义务见 `app/core/indexer/EraStore/NOTICE.md`。
- **提交 = 写 Manifest → fsync → 覆盖较旧槽 → fsync**；槽里的 `slot_seq` 单调递增，打开时取"CRC 有效且 `slot_seq` 最大"的那个。
- **崩溃安全**：尾部未提交的字节没人指向，直接忽略；两槽都坏 → 尝试上一世代 → 都坏 → 重建。
- **增量不换文件**：同一世代文件内追加段；**全量重建**才写新世代文件并替换 `CURRENT`。
- **varint = 无符号 LEB128**；所有多字节整数显式小端；偏移一律 `long`；
- **所有偏移都是绝对偏移**；读取前校验 `off+len` 不越界、Section CRC 一致；
- **旧 Manifest / 被合并段算"垃圾字节"**：`era-index stats` 单独报告；只有世代切换（全量重建）才物理回收，合并只让它们不再被引用；不靠"每次打开重写文件"。

**格式演进规则**（避免"格式一升级就得重建历史"）：

| 变更 | 规则 |
|---|---|
| 新增可选段 / 可选字段 | 用 `section_type` 新值或 `flags` 位；旧读者跳过，不报错 |
| 改变现有段语义 | 必须升 `format`（major）；旧文件直接作废重建，**不做就地升级** |
| 预留字段 | 写 0，读时忽略；不得用"预留位"做实验特性 |
| 未知 required flag | 拒绝打开并降级 `LIKE`，不允许"猜着读" |
| 文件来自不可信来源 | 所有长度 / 计数先做上限校验（段 ≤ 文件大小、doc_count ≤ 2^32、词典块 ≤ 4KB），防止恶意文件触发巨量分配 |

#### 3.3.0.2 词典编码

词典是**一棵**按字节序排列的词典，键 = `field_id(1B) || term_utf8`，所以同一字段族词条天然连续、前缀查询是一段连续区间（不存在跨字段误命中）、`df` 就在词条里（计划期不需要任何统计表）。

**块结构**（每 64 个词条一块）：块头 8B（`term_count u8`、`first_len u8`、`flags u8`、`reserved`、`crc32c u32`）；首词完整存储；词条用前编码（`shared u8` + `suffix_len u8`（255 用 u16 转义）+ `suffix` + `df varint` + `post_off u32` + `flags u8`）。**块索引**（独立段）每块一条 `{prefix8[8], block_off u32, block_len u32}`（16B）：查找先二分 `prefix8`、再块内线性扫（≤64 条），`prefix8` 相同的块需向相邻块扩展；前缀用 `lower_bound(field_id || prefix)` 扫到不匹配为止，上界为 `prefix || 0xFF…`。**不做 DAWG / 双数组 trie**（前编码 + 块索引已接近熵，Trie 构建与更新不划算）；词条长度上限 255B（UTF-8），超长拒绝并记 warn。预期词典比"b-tree + 重复 term 指针"小 **35–50%**。

#### 3.3.0.3 倒排与位置编码

**倒排块**（每 128 doc 一块）：块头 14B（`doc_count u16`、`last_doc u32`、`max_tf u16`、`flags u8`、`crc32c u32`、`tf_exc_count u8`）；tf 位图 16B（128 bit，`1` 表示 tf=1）；doc 序列 `doc_delta varint`；tf 例外表（仅 `tf>1` 的 doc：`doc_index u8` + `tf varint`）；位置块偏移 4B（无位置为 0）。

- **每块独立编码**：首个 `doc_delta` 相对 0，块内后续为与前一个的差值，跳块不依赖上一块；块内严格递增；`Advance(target)` 用 `last_doc` 跳过整块。
- **tf=1 不付字节**：位图 16B/128 doc ≈ 0.125B/doc，只有重复词进例外表，比"每个 posting 一个 tf 字节"省 **70–90%**，且解码是位测试。
- **O11 `docs_packed`**（倒排块 flags `0x02`）：逐块比较 `doc_delta` 的 varint 与位打包（`width u8` + `ceil(doc_count*width/8)` B，LSB-first）字节数取小者，相等保留 varint；离群 Δ 抬宽时整块回落 varint（PForDelta 退化形式，无例外帧）。
- **O12 `trimmed_bitmap`**（flags `0x04`）：tf 位图按 `doc_count` 裁到 `ceil(doc_count/8)` B（旧格式固定 16B），读侧按 flags 选长度。

**位置块**（独立段，只有 `has_positions` 的词条才有）：块头（`doc_count u16`、`last_doc u32`、`flags u8`、`crc32c u32`，对齐后 12B）；flags `0x01 = has_positions`、`0x02 = positions_packed`（O8）；块体二选一——varint 形态 `doc_delta varint` + `pos_count varint` + 逐位置 Δvarint；packed 形态外加 `width u8`（该 doc 最大 Δpos 位宽 0..31）+ 按 LSB-first 打包的 Δpositions。写侧逐块取较小者（相等保留 varint），新 reader 同时接受两种块体，旧 reader 因未知 flags 位拒绝 packed 块。位置按**段内 token 序号**记录，`seg_sep` 也占一个位置（跨段相邻天然被阻断）；位置块与倒排块按相同 doc 顺序排列，短语查询只对候选 doc 解码位置；不做字符级偏移（高亮由 DocStore 原文重算）。预期倒排比固定 u32 小 **40–60%**，位置比"原始 int32 列表"小 **50–70%**。

#### 3.3.0.4 DocStore 与文档映射

DocStore 是**列式**的，只服务三件事：精确度复核、结果字段、歌词片段定位。列：`track`（16B MD5，结果唯一键）、`rev`（16B 内容指纹）、`script_bits`（u16 脚本画像）、`flags`（u8：是否有译文 / 音译 / 侧车）、`doc_len`（u16 × 6 每字段 token 数，溢出进侧表）、`title`（偏移表 + UTF-8 归一原文）、`artist_id` + `artist_dict`（歌手重复度高，字典化收益大）、`album_id` + `album_dict`（重复度更高）、`docmap`（`hash(track) → local_doc`，只给工具与增量用，**查询不读**）。

- **doc 引用**：`doc_ref = (segment_id << 32) | local_doc_id`（u64）；倒排只存 local id；结果按 `track` 去重，保留"最新段 / 最新版本"。
- `docmap` 不参与查询：候选 ≤5k，用内存字典按 `track` 去重即可，避免打开时构建全局映射。
- 预期 DocStore 只占索引的 **5–10%**（50k 曲约 5–10 MB）。**不把歌词原文塞进 DocStore**（体积与"片段从 `library.db` 取"的初衷冲突），歌词精确度只做近似（命中段长度 / 覆盖度），因为歌词本就是低置信信号。

#### 3.3.0.5 查询执行与剪枝（无 SQL）

**迭代器**（全部 `ref struct`，只读 `Span<byte>`）：`TermIter`（词典命中 → 倒排块顺序解码，`Advance(doc)` 走块头跳过）、`PrefixIter`（词典区间内多词倒排归并）、`AndIter`（leapfrog 求交）、`OrIter`（小顶堆归并）、`PhraseIter`（位置块解码 + 同段相邻判定；无位置字段自动降级 `AndIter` 并置 `positioned=false`）、`DocIter`（顺序扫 DocStore，纯元数据短查询 / `min_match` 兜底）。

**剪枝与内存**：步骤按 `kind_rank` 从高到低执行；堆满后若当前 step 的 `kind_rank` **严格劣于**堆内最差候选则跳过整个 step；单步有 `Cap`，合并后候选总量 ≤ `kMergeCap`；`deadline` 每 4096 doc 检查一次，超时置 `partial`；`total` 只在 `capped` / `exact` 模式计数（段内 bitset 去重，数到 10001 即停）。**不做 WAND / block-max 打分剪枝**（桶序第一键是 `kind` 不是 tf）。查询期内存预算（`rss_query ≤ 60 MB` 的落点）：候选表 5k × 48B ≈ 240 KB、top-k 堆 10k × 32B ≈ 320 KB、bitset 每段 2 KB（池 64 个 ≈ 128 KB）、解码缓冲 2 × 4 KB/迭代器、DocStore 块 1 MB，**常态合计 < 2 MB**；**每查询不得产生大对象分配**（>85KB 进 LOH），候选 / 堆 / bitset 全部池化。

#### 3.3.0.6 构建、合并与回收

构建流水线：读 `library.db`（512 曲/批）→ 并行分析（N-1 worker，纯函数）→ 单写者做 term 内部化（`Dictionary<byte[], int>` + 单一 arena 存 UTF-8，避免每 token 一个 string）与倒排累积 → 64MB 或 16k doc 刷段（写段 + CRC）→ 每 128 曲提交一次 `gen`（增量；全量构建收尾一次提交）。**确定性**：worker 输出按 doc_id 排序后交给写者、词典刷段前按字节序排序，同样输入必得同样段；内存上限靠"流式 + 及时刷段 + 复用缓冲"，不靠 GC 调参；歌词每层 xxHash64 行哈希去重后再分词；进度回调每 50 曲或阶段切换一次。

合并与回收：分层（tiered）合并（段按 doc 数分桶 ≤16k / ≤64k / …，同层 ≥4 段合并进下一层），**段数上限 64**（保证 Manifest ≤64KB、`open` 不被段列表拖慢）；触发为死行 ≥20% 或段数 ≥24，单次预算 2s；只搬活 doc、按 term 归并倒排并重算 `df` / `max_tf`；原子性靠"新段 → 新 Manifest → 提交槽"，失败不回滚已提交增量。写放大约 `log₄(N/16k)` 次（50k 曲 ≈1–2 次）；旧段字节成为垃圾（单文件不能原地删），垃圾 >30% 时排一次全量重建顺带回收；`era-index stats` 同时报 `live_bytes` 与 `file_bytes`。

#### 3.3.0.7 崩溃、并发与自愈

| 场景 | 规则 |
|---|---|
| 提交 | 数据段 + CRC → `fsync` → Manifest → `fsync` → 提交槽 → `fsync` |
| 掉电 / kill -9 | 提交槽只会指向旧或新；未提交尾部忽略；CRC 不符回退另一槽 |
| 并发读 / 写 | 读者持 `(gen, manifest)` 快照、无锁；写者取进程级排它锁（`flock` / `LockFileEx`），5s 取不到 → 只读模式 |
| 全量切换 | 新世代文件 + `CURRENT` 原子替换；旧世代宽限期后删除 |
| 只读介质 / 网络盘 | mmap 或排它锁不可用 → 禁用索引，降级 `LIKE` |
| 文件损坏 | 打开只校验 Header + 槽 + Manifest；全量校验走 `era-index verify`；两槽都坏 → 重建 |
| 归档 | 坏文件最多留 1 份 `search.corrupt.<ts>`，**只归档不读取** |

#### 3.3.0.8 体积模型（50k 曲，估算）

| 组成 | 估算 | 说明 |
|---|---|---|
| 词典 | 25–45 MB | 唯一词 2–4M；前编码后平均 10–14B/词 |
| 倒排 | 100–135 MB | 约 70–90M postings；Δvarint（<128 占 1B）+ tf 位图 |
| 位置 | 70–95 MB | 约 60–80M 位置；Δvarint / 逐块位打包（O8） |
| DocStore | 5–10 MB | 列式 + 歌手/专辑字典 |
| 统计 / 墓碑 / 块索引 | 2–5 MB | 与文档数线性 |
| **合计** | **202–290 MB** | 现状 382.5 MB → v1 0.53–0.76×；位打包 / 例外优化后 0.45–0.65× |

已落地的编码优化：O8 位置块位打包（5k Positions −4.16%、文件 −2.68%，查询质量逐题不变）、O11/O12 倒排块紧凑化（5k Postings −2.46%、文件 −0.476%，qbench 逐题一致）；带例外帧的完整 PForDelta 可再降 8–15% 但复杂度更高，未启用。**不关任何功能也能压到 0.80× 以内**，能否到 0.60× 取决于编码优化落地。

#### 3.3.0.9 性能模型、优化清单与代价

| 操作 | 成本 | 说明 |
|---|---|---|
| 词典二分 | 2–4 次块索引 + 1 次块内扫 | 块索引顺序读，缓存友好 |
| 倒排解码 / 位置解码 | ~50–100M doc/s / ~30–60M pos/s | Δvarint；位置只在短语 / 邻近度需要时 |
| DocStore 复核 | ~2k 次短串比较 / ms | 列式块读，顺序 |
| 堆排序 / open | O(n log k) / < 1 ms | k = limit，n ≤ 5k；open 只读 64B + 64B + Manifest |

目标：字面 P50 1–2 ms，含读音 3–6 ms；冷首查 ≤30 ms；open ≤10 ms。优化清单（按 ROI）：**O1–O5** 前编码词典 / Δvarint 倒排 + 跳块 / 独立位置块 / DocStore 列式 + 字典 / tf=1 位图（均已含 v1，分别 −35–50% / −40–60% / −50–70% / −30–40% / −70–90%）；**O6** 结果 LRU 键含 `gen`/`scheme`（P50 −30%，≤128 条）；**O7** 候选 bitset 去重（−20–30%）；**O8** 位打包（位置块与倒排块 O11/O12 已落地）；**O9** SIMD varint（×1.5–2）；**O10** 预取（P95 −10–20%，需实测）。O1–O7 是 v1 必须，O8–O12 仅在 §8.0 未达标时启用并附前后对比；**不做**通用压缩（zstd / Brotli）与 Bloom filter，除非实测到明显空查放大。

**代价与边界**：实现量约 8–10 人周；**必须**做差分测试（同语料同查询集与朴素内存参考实现逐条比对，体积 / 耗时与 S0 基线对拍）、模糊测试（随机字节喂 `verify` / 打开 / 查询，只能"报错或降级"）、崩溃注入（"写段后 / 写 Manifest 后 / 写槽前"分别 kill，只能回到旧 `gen`）；GC 侧解码循环用 `Span<byte>` / `ArrayPool`、迭代器 `ref struct`，热点确认后再考虑把解码下沉 Zig 内核（**格式与 ABI 不变**）；无 SQL 诊断由 `era-index dump / verify / stats / facets / health` 覆盖。风险被"索引是派生数据"限制：损坏最多重建，不丢用户数据。

**合并代价**：`L = max(0, ceil(log₄(N/S)))`（`S=16k`），单 doc 重写次数 `A = 1 + L`——3k → 1 段 / A=1；30k → 2 / 2；48.7k → 4 / 2；200k → 13 / 3；50k 曲 250MB 索引全生命周期写约 500MB。死行触发的额外合并按 `d/(1-d)` 计（`d=10%` → +11%）；合并不重新分析文本，速度只与字节数有关；2s 预算按 80–150 MB/s 吞吐、单次输入 ≤ `2×S` 估算。

**引擎级基准（不进 CI）**：`bench/erastore/` 只测存储层（不掺查询语义），`build` / `open` / `query` / `merge` / `verify` 各输出一份 JSON；`NaiveIndex` 作参考实现比较 **top-20 顺序**；O1–O10 每项一个构建 flag，**任何 flag 组合下查询结果必须逐条一致**；默认 `PROFILE=quick`，`PROFILE=full` 需 `ALLOW_LONG_BENCH=1`。

#### 3.3.1 逻辑模型与字段族（存储无关）

**Doc 记录（DocStore，列式）**：`doc_id`（u32，写入时分配，结果按 `track_id` 去重后取最新版本）、`track_id`（16B MD5，跨模块唯一键，UI 只见它）、`rev`（16B 内容指纹）、`title_norm` / `artist_norm` / `album_norm`（UTF-8，精确度复核 / 高亮 / explain）、`script_bits`（u16，库画像与降级判断）、`doc_len[field]`（u32 × N，bm25 与覆盖率）、`flags`（u8）。

**字段族（`field_id`，同一棵词典内的命名空间）**：

| field_id | 内容 | 位置 | 说明 |
|---|---|---|---|
| `0x01–0x03` | title / artist / album 字面 | ✅ | bigram + 首尾 unigram |
| `0x04` | filename 字面 | ✅ | 日文文件名读音另计 |
| `0x05` | lyrics 原文 | ✅ | 行级去重后写 |
| `0x06` | lyrics 译文 | ✅ | 无译文层则不写 |
| `0x07` | lyrics 音译 | ❌（S2 保留项） | 仅显式音译层；短语降级为 AND |
| `0x11–0x13` | title / artist / album 拼音 | ✅ | 段内逐字对齐 |
| `0x14–0x16` | title / artist / album 首字母 | ✅ | 只出 bigram |
| `0x17` | 日 / 韩读音 | ✅ | 仅库画像命中时写 |
| `0x21` | lyrics 拼音 | ✅ | **必须保留位置**：5k qbench eval 证明免位置会让 P@1 0.973→0.838 |
| `0x22` | lyrics 首字母 | ✅ | 默认不写，设置项可开 |

> 位置默认**除 `0x07` 外全字段都写**；生产全量 / 增量 `EraStore.BuildDefaults` 只给可选音译层免位置，`PinyinLyrics` 与其余字段保持位置。旧索引仍可读（它们只是保留位置）。

**版本锚（写进 Manifest，一票否决）**：`index_format` = **2**（EraStore 物理格式；v2 起文件头携带溯源标识，展示用不参与门禁；与 v7 的 8 无关）；`normalizer_version` = 1；`tokenizer_version` = 2（bigram + 首字母 bigram；去重 / 截断规则变化也必须递增）；`scheme_version` = 1；`data_pack_id` = manifest 哈希；`options_bits`（见 §3.4.4）；`capabilities`（由段头与词典实际内容推导）。

**为什么 EraStore 能消解现状问题**：字面查询只读 `0x01–0x07` 的词典区间，完全不碰 `0x11–0x22`（解决 6.5–9.7× 慢）；读音是同一棵词典的独立命名空间，不查询就不解码（解决 139 MiB 派生体积）；DocStore 有归一原文，候选 ≤ 数千时**精确复核**（解决"无法判断命中字段 / 精确度"）；首字母改 bigram + 位置（解决"只能整段匹配"）；维度是 `field_id` 命名空间，只有 `data_pack_id` 变化才全量重建（解决"每加维度就重建"）；词典条目自带 `df`（`hot_terms` / `vocab_meta` 两张表都不存在）。

#### 3.3.2 Token 生成规格（按脚本 × 字段）

| 脚本 | 字面 token | 读音 token | 首字母 token | 备注 |
|---|---|---|---|---|
| Han（连续段长 L） | `L-1` 个 bigram + 首字 + 末字（`L=1` 时 1 个 unigram） | 每字 1 音节（段级完整性前提） | `L=1`→1 字符；`L≥2`→`L-1` 个 bigram | 两种读音来源互斥 |
| Kana | 同 Han | 罗马字（规范形）bigram | 无 | 只进读音列 |
| Hangul | 同 Han | 国语罗马字 bigram | 无 | 同上 |
| Latin / Digit | 整词小写（不做 n-gram） | 无 | 无 | 查询侧拉丁词会去匹配拼音 / 首字母列 |
| 其他（符号等） | 不产 token | — | — | 分隔符 |

> **两种读音来源互斥**：Han 段的读音视图要么是中文拼音（写 `pinyin_meta_tok`），要么是日文音训读（写 `reading_meta_tok`，仅当整首被判定为日文），不重复写两列。

字段级规则：title / artist / album 字面 + 拼音 + 首字母（日文时读音）；filename 只字面 + 日文读音（不产拼音 / 首字母）；lyrics 原文 字面 + 拼音默认写、首字母默认关（单字查询仍不查歌词列）；lyrics_tr / lyrics_rom 只字面（层本身已是派生）；全部字段段间插入 `seg_sep` 哨兵。首字母**只出 bigram、不出 unigram**：`xzq → "xz zq"`，查询 `xz`（term）与 `xzq`（短语）都能命中，查询 `x` 不生成首字母步。

#### 3.3.3 写入不变量（段式）

一次写入 = 一个内存段批次；文档 / 词典 / 倒排 / 统计的一致性由**同一次提交**保证，不靠"多张表同事务"：

1. **旧版本先 tombstone**：不原地改倒排；更新写新 `doc_id`，查询按 `track_id` 取最新非 tombstone 版本。**词典与倒排同批**：某 term 的 `df` 与 `postings_offset` 必须与倒排块一起写。
2. **段哨兵 `seg_sep`**（字面量建议 `zzsepzz`）：阻断跨段短语（title 末字 + artist 首字被当相邻）；代价每段 1 token（30k × 平均 40 段 ≈ 120 万，可忽略）；从 df 统计、纠错候选、模糊词表中排除，查询侧永不生成。
3. **空串不产词条**（词典里不出现空 term）；**`rev` 与内容同一批提交**；**`gen` 每批 +1**（一批默认 128 曲）。

读取不变量：查询只读 `(gen, manifest)` 快照；**绝不**在读路径合并段、回收 tombstone、改写文件。

#### 3.3.4 v7 列 → EraStore 字段族（仅供理解；不实现旧索引读取）

`title_tok` / `artist_tok` / `album_tok` / `filename_tok` → `0x01–0x04`（完全一致）；`lyrics_tok` / `lyrics_tr_tok` / `lyrics_rom_tok` → `0x05–0x07`（行级去重后一致）；`pinyin_meta_tok` / `initials_meta_tok` / `reading_meta_tok` → `0x11–0x17`（首字母改 bigram，`tokenizer_version+1`）；`pinyin_lyrics_tok` → `0x21`（默认写，设置项可关）；`initials_lyrics_tok` → `0x22`（默认关）；`search_docs.reading_tok` **删除**（DocStore 原文可复核）；`search_docs.indexed_mtime` → `DocStore.rev`（语义从"时间"变"指纹"）；`search_meta.has_*` → `DocStore.script_bits` + `Stats`。

### 3.4 第 4 层：方案层（Scheme）与算法注册表

> **降级 ≠ 回退**：降级是同一代代码内换成更弱的方案（`default@1` → `fast@1`），目的是"能力不足时仍可用"；本项目**不提供任何回到旧实现、旧符号、旧索引的路径**。

**三个概念**：**角色（Role）** = 一类可替换的算法职责（`Tokenizer` / `ReadingProvider` / `Matcher` / `Ranker` / `PostProcessor` / `IndexStore`）；**实现（Implementation）** = 某个角色的具体算法，自带 id 与能力声明（`bigram@1`、`trigram@1`、`pinyin@1`、`ja-unihan@1`、`exact@1`、`prefix@1`、`phonetic@1`、`typo-damerau@1`、`bucket@1`）；**方案（Scheme）** = 一次检索的完整组合：

```text
Scheme = { id, version, requires:[capability...], matchers:[matcherId...]（有序，决定步骤集合）,
           ranker: rankerId, post:[postProcessorId...], policy{ minMatch, caps, thresholds... },
           degradeTo: schemeId | null }
```

**接口**（C#，名字可调整，职责固定）：`ITokenizer`（`Id` / `Produces` / `Analyze(text, field)`）、`IReadingProvider`（`TryReading(run, out reading)`）、`IMatcher`（`Id` / `Kind` / `Supports(term, caps)` / `Compile(term, ctx)`）、`IRanker`（`Compare(a, b)`）、`IPostProcessor`（`Apply(c, ctx)`）、`IIndexStore`（Open/Put/Delete/Query/Merge，唯一实现 = EraStore）、`ISchemeRegistry`（`Resolve(id, caps)`）。三条设计约束：角色之间不互相 `new`（全部注册表注入）；实现只声明能力、不声明"我比谁好"；`Compile` 是纯函数（只吃 `QueryTerm + CompileContext`，不出 IO、不查库）。

**内置方案（四个，可并存）**：

| scheme | matchers（有序） | ranker | 典型用途 | 降级到 |
|---|---|---|---|---|
| `fast@1` | `exact` → `prefix` | `bucket@1` | 大库 / 低延迟；不做读音与容错 | `default@1` |
| `default@1` | `exact` → `prefix` → `drop` → `phonetic-meta` → `reading` → `cross-lingual` → `typo1` | `bucket@1` | 日常搜索（对齐现状能力） | `fast@1` |
| `recall@1` | `default@1` 的 matchers + `phonetic-lyrics` + `typo2`（**组合，不是继承**） | `bucket@1` | "深度搜索 / 我确定库里有" | `default@1` |
| `minimal@1` | `exact`（按 scope 取列；有歌词能力时也含歌词） | `bucket@1` | 降级链终点 / 索引能力残缺 | — |

同一套引擎还服务不同**入口**（入口只是 `scheme + scope + 字段族` 的组合）：曲库全局搜索 = `default@1` + `all`；曲库元数据快搜 = `fast@1` + `metadata`（大库 / 边输边搜）；播放列表内搜索 = `default@1` + `metadata` + 列表 id 过滤；歌词搜索 = 推荐 `recall@1` + `lyrics`（S1 起提供）；深度找回 = `recall@1` + `all`。

**能力协商（启动期一次，不在查询期试错）**：`Resolve(requestedId, indexCaps)` 逐级比较 `scheme.Requires - indexCaps`，缺能力则 log info 并走 `degradeTo`，最终落到 `minimal@1`。能力清单（构建收尾写入 `Manifest.capabilities`，方案只读）：`surface_text`（DocStore 有归一标题 / 歌手 / 专辑，EraStore 固有）、`literal_lyrics`（`0x05–0x07` 有词条，索引歌词开启时）、`phonetic_meta`（`0x11–0x17`，`pinyin=1`）、`phonetic_lyrics_pinyin`（`0x21`，`lyrics_pinyin=1` 默认开）、`phonetic_lyrics_initials`（`0x22`，`lyrics_initials=1` 默认关）、`readings`（`0x17`，库画像含日 / 韩且生成成功）、`initials_bigram`（`tokenizer_version ≥ 2`）、`lyrics_layers`、`df_snapshot`（固有）、`typo_vocab`（固有）、`highlight_offsets`（v2 固有）、`cross_lingual`（S4 有策展双语表）。

`Manifest.options_bits`（影响索引内容，进 `rev` 与重建闸门）：bit 0 `pinyin`（默认 1）、bit 1 `lyrics_pinyin`（1）、bit 2 `lyrics_initials`（0）、bit 3 `lrc`（0）、bit 4 `romaji_lyrics`（0）、bit 7 `initialsLyrics`（0）。

> 新增 capability 或 bit 必须同时更新：Manifest 写入、方案 `requires`、健康报告、golden vectors。漏一处就会出现"方案以为有、索引其实没有"的静默降级。

- 请求可显式指定 `scheme`（不指定用默认）；实际使用的方案与缺失能力必须出现在 `explain` 与健康报告里。**降级是静默可用的**（用户永远能拿到结果，只是档位低一档），日志里留证据；**兜底方案 `minimal@1`** 只依赖 `surface_text`，注册表启动时做**环检测**（`a.degradeTo=b` 且 `b.degradeTo=a` 直接拒绝启动）；**scope 不参与方案选择**（scope 只裁剪列，所有 scheme 都支持三种 scope）。

**稳定性规则（防止方案层自己变成补丁堆）**：已发布 scheme 不可变（有向量后只能新增 `default@2`）；删除实现前先退役方案（启动期做引用完整性检查）；向量按方案分组；新增算法不改旧向量；性能预算按方案设（`fast@1` 的 P95 预算比 `recall@1` 严）；`disabledByDefault` 只影响"新请求默认选谁"。

**为什么不用"布尔开关 + 条件编译"**：现状 20 多个 `const` 构成 2ⁿ 种未测试组合，谁也说不清"关掉 A 打开 B"是什么语义。方案层把组合**枚举化**：每个方案有名字、有向量、有预算、有降级目标。

### 3.5 第 5 层：查询计划（替代"六趟 + 短路"）

**先分类，再编译，最后定预算**——前两步是纯函数，预算阶段只允许点查（不允许扫描）。步骤声明（顺序即优先级，**不依赖运行期命中数**）：

| # | step | 何时生成 | 候选预算 | 备注 |
|---|---|---|---|---|
| 1 | `literal-exact` | 总有 | 2k | `n≤2` 时全 term 必须命中；`n≥3` 按 `minMatch` |
| 2 | `literal-prefix` | 末 term 可前缀（拉丁/拼音 ≥3，CJK 走 `字*`） | 2k | 与 #1 同一次执行，kind 降一档 |
| 3 | `literal-drop` | term 数 ≥3 | 1k/轮，≤2 轮 | **先减词**，按 info + 字段亲和度决定丢哪个 |
| 4 | `phonetic-exact` | 有可读音 term（单 CJK 字不生成） | 1k | 与 #1–#3 分开执行，单独产 evidence |
| 5 | `reading` | 库画像含日/韩 且 query 是拉丁 | 500 | 读音 bigram 短语 |
| 6 | `cross-lingual` | 有高置信候选（策展表，**非** Unihan 全量释义） | 300 | 最低档；单字禁止 |
| 7 | `typo` | 拉丁 term 长度 ≥4，且未超热词阈值 | 300 | 词长阶梯：≥4→1 错，≥7→2 错 |

三条硬规则（与现状最大差别）：① **放宽方向只允许"减约束"，不允许"换维度"**（先丢词仍是字面，再读音，最后容错）；② **最少命中数用分段曲线**：`n=1 → 1`；`n=2 → 2`（禁止退化成单字）；`n≥3 → ceil(2n/3)`，曲线是 `SearchPolicy` 字段、版控后可调；③ **预算由统计决定**：`stats.df(term)/N` 超阈值的 term 不生成前缀 / 读音 / 容错步骤（等价 Lucene `maxQueryFrequency`，但用累计候选估计）。现状的 `MinExact` 是"结果数量开关"，新计划的 `budget` 是"候选规模开关"——后者不改变语义，可放心在不同规模库上用。

**执行层面的短路保留但语义不同**：只有"更高 kind 的候选已填满 top-k"才跳过后续步骤（`StepDominated`）——这是**省钱**不是**定语义**，因为所有 evidence 都进同一桶序，被跳过的步骤最多产出更低桶候选。

**数据结构（字段名即契约）**：`MatchKind` = `Exact | Phrase | Prefix | Partial | PinyinExact | PinyinPhrase | Initials | Reading | CrossLingual | Typo`；`FieldKind` = `Title | Artist | Album | Filename | Lyrics | LyricsTr | LyricsRom`；`QueryTerm(Surface, Script, ReadingEligible, TypoEligible)`；`Step(Kind, FieldFamily, Field, Op, Terms, CoveredTerms, Cap, EstimatedCandidates)`；`QueryPlan(Terms, Steps, MinMatch, SchemeId, MissingCaps)`；`Evidence(Kind, Field, MatchedTerms, Coverage, Positioned)`；`DocRef(Segment, Local)`；`Candidate(Doc, TrackId, Evidence, Bm25)`。`Step` 带 `FieldFamily` 的意义：查询构造时就拿到归因的一半（`kind` 来自步骤、`field` 来自字段族），剩下一半（精确度 / 覆盖度）由 3.6.3 复核补齐。

**步骤编译模板（`meta_fields = 0x01–0x04`）**：`literal-exact`（CJK 词）用 `TermIter(meta_fields, "晴天")`，单字必须走 `PrefixIter` 否则中间字查不到；多 term 用 `AndIter`（每词各自建迭代器，**禁止拼字符串**）；拉丁/数字长度 <3 不加前缀；`literal-prefix` 只作用于末词且长度 ≥3；歌词族在 `scope=all|lyrics` 用 `TermIter(0x05–0x07, t)`，单字查询不进这一族；拼音用 `PhraseIter(0x11–0x13, ["wo","ai","ni"])`（多音节相邻，单音节 ≥3 才前缀）；歌词拼音用 `PhraseIter(0x21, …)`，若未存位置 → 自动降级 `AndIter` 并在 `explain` 标注；首字母用 `PhraseIter(0x14–0x16, ["xz","zq"])`（单字母不生成，`xz` 用 Term、`xzq` 用 Phrase）；`reading` 用 `PhraseIter(0x17, romaji_bigrams)`（必须与索引侧同一个 bigram 函数）；`cross-lingual` 用 `OrIter`（最低桶，单字禁止）；`typo` 在词典前缀桶内变异体（首字符替换不生成，变体 ≤32）。**Step 里存词元与操作符，不拼查询字符串**——查询语法不再是攻击面，也不需要转义规则。

**EraStore 六条执行不变量**：① 区间必须带 `field_id`，禁止跨字段扫描；② 前缀上界用 `prefix || 0xFF…`（UTF-8 字节序）且不越过 `field_id` 边界；③ 位置只对存了位置的字段可用（`PhraseIter` 遇无位置字段降级 `AndIter` 并在 `explain` 标 `positioned=false`，不许静默改语义）；④ 块跳过依赖 `last_doc_id` 单调（块内 doc_id 严格递增）；⑤ `seg_sep` 不参与 df 统计 / 纠错候选 / 前缀展开；⑥ 同一 `(gen, scheme)` 下迭代顺序确定。

**`scope` 语义（S1 起三种，与 `scheme` 正交）**：

| scope | 字面字段族 | 读音字段族 | 单字查询 | 说明 |
|---|---|---|---|---|
| `all` | `0x01–0x07` | `0x11–0x17` + `0x21` | 只查元数据 | 默认范围 |
| `metadata` | `0x01–0x04` | `0x11–0x17` | 允许 | 快搜 / 播放列表内搜索 |
| `lyrics` | `0x05–0x07` | `0x21` / `0x22` | **禁止，返回空** | 单字在歌词里没有检索意图 |

实现约束：生成步骤时按 scope 裁剪列集合（**不是查询后过滤**，后者会把 `total` 算错）；`scope=lyrics` 下 `field` 只能是歌词族；跨语言候选只在其候选能落进当前 scope 的列时才生成步骤；缓存键、指标、回放 JSONL 都必须带 `scope`。

**预算估计与 df 快照**：词典条目自带 `df`，预算阶段对每词做一次词典二分即可（O(log V)，不解码倒排）。`Stats` 段（构建收尾写一次，查询只读）含 `n_docs` / `doc_count[field]` / `total_len[field]` / `reading_complete_ratio` / `pending_writes` / `pending_deletes` / `last_merge_at`。估计公式（零倒排解码）：`est = N * Π(df(term_i)/N)`；`est_prefix = Σ df(区间内的词)`；`est_typo = est * variants(term)`。规则：`N=0` 直接返回空；任一步 `est > Policy.StepCandidateFactor × Cap`（默认 4×）→ 不生成该步；若删该步会导致"只剩字面步"（如单字查询）则改为压缩 `Cap`；词典查不到该词 → `df=0`，该步不生成。**多词最少命中与丢词**：`terms` 从 `AnalyzeQuery` 的段序列展开（不按空白切原串）；`n=1` → `minMatch=1` 只跑 literal（拉丁词长度 ≥3 才追加 phonetic，单 CJK 字不追加 phonetic / reading / cross-lingual）；`n=2` → `minMatch=2` 且不生成丢词步（两字退化成单字正是 M-3）；`n≥3` → `minMatch=ceil(2n/3)`。丢词只生成 ≤3 个子集：`info(t) = log(N / max(df(t),1))`、`role(t) = title命中?2 : artist命中?1 : 0`、`score(S) = Σ info(t) + 0.5 * Σ role(t)`，取分数最高的 3 个（同分保持原词序）；`n ≤ 8` 穷举，`n > 8` 按 info 排序取前 `minMatch` 个 + 两个相邻替换变体；`n > 4` 时只对 info 最高的 4 个 term 探测 `role`。每轮命中数达 `minMatch` 即停，最多 2 轮；丢词步 `kind` 记为 `Partial`，**永远低于**任何全 term 命中的 kind。

**计划 → 迭代器与短语**：`Term` → `TermIter(field, terms[0])`；`Prefix` → `PrefixIter(…, maxExp)`（超限截断并置 `truncated`）；`And` / `Or` → `AndIter` / `OrIter`（每 term 一个 `TermIter`）；`Phrase` → `PhraseIter(AndIter(children), terms)`。`IDocIter` 契约：`Current`（段内局部 doc_id）、`Next()`、`Advance(target)`（前进到第一个 ≥ target 的 doc，`Next() ≡ Advance(Current+1)`）、`Positions()`；`AndIter` 用 leapfrog（取子迭代器当前最大值 `m`，把 `< m` 的都 `Advance(m)`，全相等才产出），`OrIter` 用小顶堆，`PrefixIter` 词典区间内逐 term 建 `TermIter` 再归并。迭代器绑定一个段读取器、不跨线程；`Positions()` 只对 `Current` 有效；`Dispose()` 只归还池化缓冲（mmap 归索引句柄）。**短语**：要求所有 term 存在且位置相邻（`posLists[0]` 的每个起点上后续 term 依次 `lower_bound(cur+1)` 且差恰为 1）；位置按段内 token 序号递增，`seg_sep` 占一个位置（跨段相邻差 ≥2，天然不命中）；任一 term 无位置 → **自动降级** `AndIter` 并标 `positioned=false`；短语只允许在同一字段族内。

**执行循环、分层排序与 total**：`effectiveLimit = min(request.limit, 10000)`，整体 `deadline = now + 50ms`；步骤按 `kindRank` 升序，`StepDominated` 命中断整个循环（`trace.skipped{reason=kind_dominated}`），单步 deadline 150ms 且每 4096 doc 检查一次；每步产 `Evidence(Kind, FieldFamily, Coverage, Positioned)` 并 `Merge`，`stepEmitted >= step.Cap` 即停；最后 `Rank` → `ResolveTrackIds`（过滤已不在 `library.db` 的 track）→ 切片 + 游标。`StepDominated` 判据：堆未满则 false，否则 `RankOf(heap.Worst.Kind) < RankOf(step.Kind)`（严格小于，相等不跳）；`plan.Steps` 必须按 `kindRank` 非降序生成（debug 断言）。**分层排序**：先按 `(kindRank, coverageLevel, fieldRank)` 分组（全是内存字段）→ 组间字典序输出 → 只有"最后一个可能被 limit 截断的组"计算 exactness（批量 DocStore 读取）→ 组内并列时算 proximity → 最后 bm25、docId；`coverageLevel` 量化到 1/4 档。**`total` 三种模式**：`none`（默认，不统计，`total=-1`）；`capped`（段内 bitset 标记，数到 10001 即停，`totalExact=false`）；`exact`（禁用 kind 剪枝与 Cap，跑完所有步骤，`totalExact=true`，可能 `partial`）；`exact` 超时降级为 `capped`。

**证据合并与边界用例**：合并时 `kind` 取**最高档**；`coverage` **跟随最高 kind 的那条证据**（同 kind 取最大），**不跨 kind 求并集**；`matchedTerms` 取并集但只进 `explain`；`field` 取最高 kind 的 field（同 kind 取 `FieldRank` 更小者）；`bm25` 取最小值且**仅用于桶内平局**；`provenance` 保留全部来源 step。**不累加分数**——避免弱信号叠加把候选抬进高桶（反例：`prefix` 命中 A、`exact` 命中 B，若把 coverage 并成 2/2 就得到"exact 且全覆盖"的假证据）。**边界用例（每条都要有向量）**：空串 / 全空白 → 直接返回空、不打开索引；单 CJK 字 → 只查元数据字面族，不生成读音 / 跨语言 / 容错与首字母步；两 CJK 字 → 两字短语、不生成删字变体；≥3 CJK 字 → 全 term 字面 + minMatch 曲线，不足时**先减词**；纯数字 → 字面整词；1–2 字符拉丁 → 精确 term、不做前缀 / 容错；中英混排 → 按脚本切两个 term 各自编译；纯 emoji → 返回空（不抛异常）；≥64 码点 → 截断到策略上限并记日志、只跑字面步；含查询元字符（`"` `*` `(` `:` `OR`）→ 作为普通字符进入词元；全角 / 带重音 / 繁体 / 假名 / 谚文 → 归一化后按对应脚本处理。

### 3.6 第 6 层：分桶排序（替代单池 bm25）

排序也是可替换角色：`bucket@1` 是默认实现，任何方案都只能有**一个 ranker**（单一排序入口）。**排序键是元组，不是分数**：

```text
kind_rank        整字段精确 < 全 term 字面短语 < 全 term 字面前缀 < 部分字面
                 < 拼音全拼精确 < 拼音短语 < 首字母 < 读音 < 交叉语言 < 容错
-covered_terms   命中的查询 term 数（降序）
field_rank       title < artist < album < filename < lyrics
exactness_rank   整字段相等 < 以查询开头 < 包含 < 近似
proximity        多 term 在字段内的最小跨度（越小越好）
bm25             仅在以上全部相同时使用，且**不跨桶**
doc_id           最终稳定键（保证分页 / 重复查询确定）
```

`kind_rank` 是**整条命中的匹配类型**：查询 2 个 term 时，"两个 term 都以短语命中"高于"一个精确 + 一个前缀"，也高于"只命中一个 term"——这正是现状"跨趟合并"做不到的。实现上就是一次 `List.Sort`（候选 ≤ 数千），不需要 SQL 复杂表达式。

**不采用"加权求和"的理由**：只要权重是加法的，就存在"弱信号 × 高 TF = 强信号"的退化路径；分桶是**序**的语义，天然不可交换（与 Meilisearch `ranking_rules`、Typesense `_text_match` 位域分桶一致，见 `local-search-indexer-references.md` §3.1 / §4.5）。

**`kind_rank` 判定**：全 term 命中时——任一字段整串 == 查询（归一后）→ `Exact`；全 term 在同一字段内连续 → `Phrase`；末 term 是前缀 → `Prefix`；否则 → `Partial`。命中来自拼音列 → `PinyinPhrase`（多音节短语）/ `PinyinExact`；来自首字母列 → `Initials`；来自读音列 → `Reading`；来自跨语言列 → `CrossLingual`；否则 → `Typo`。同一 doc 被多步召回时**取最高 kind**，但保留全部 `matched_terms` 与 `field`（用于展示与回归断言）。

**比较器（7 键，稳定可复现可分页）**：`KindRank` → `Coverage`（降序）→ `FieldRank` → `ExactRank` → `Proximity` → `Bm25` → `DocId`。`FieldRank`：`Title=0, Artist=1, Album=2, Filename=3, Lyrics=4, LyricsTr=5, LyricsRom=6`。`Proximity`：多 term 在同一字段内的最小跨度（单 term = 0），歌词族无法精确计算时记 `int.MaxValue`。第 7 键保证同一查询重复执行 / 进程重启 / 翻页三者顺序一致。`bm25` 只在 1–5 全相等时生效，**永远不跨桶**。

**精确度复核（DocStore 的用途）**：候选集 ≤ Cap（默认 2k/步）时从 DocStore 一次块读取 `title_norm/artist_norm/album_norm`，`q` 为查询归一形（去空白）：`v == q` → `Exact`(0)；`v.startswith(q)` → `Prefix`(1)；`v.contains(q)` → `Contains`(2)；否则 `None`。CJK 覆盖度用**字符级**（`|q ∩ v| / |q|`，按码点、顺序敏感），拉丁多词用**词级**（命中词数 / 查询词数）。歌词族没有原文，只能给近似（命中段长度 / 查询长度）且统一降一档——**宁可把歌词命中排低，也不让它冒充标题命中**。成本 2k × 3 字段 ≈ 6k 次短串比较，< 1ms，不额外查库。成本护栏：只在**该步未截断命中数 ≤ 2048** 时读 DocStore，判定用未截断命中数（翻页 / `limit` 不影响结论）。

**top-k、分页与 `totalCount`**：排序只保证前 `kSearchIndexRankLimit`（= 10000）条；`total` 默认不计算；分页必须用 **keyset**（`after=(bucket..., docId)`），不允许 `OFFSET` 跨快照翻页；`next` 是**不透明游标**（内部编码 `(gen, kind_rank, coverage, field_rank, exact_rank, proximity, bm25, doc_id)`），客户端只回传不解析，`gen` 不符 → `next=null` + `restart=true`，`limit` 超 10000 按 10000 处理并返回 `clamped=true`；`explain.bucket` 只序列化前五个排序键。

### 3.7 归因与可解释（跨层）

每条命中带 `explain`（v2 载荷的一部分，不是"兼容追加"）：`kind` / `field` / `terms` / `coverage` / `bucket` / `scheme` / `highlight`。用途：UI 做"命中在歌词"的角标；回归测试断言"这条必须由 literal-exact 召回"；排查"爱 → 恨"类问题直接看 `kind` 与 `field`。

`explain` 契约要点（完整字段见附录 D.3.1）：`version=1`；`kind` 为 `MatchKind` 小写形式；`field` 为 `FieldKind` 小写形式（多字段命中取最高）；`terms` 为实际命中的查询 term（归一后）；`coverage` 0..1；`exact` ∈ `equal|prefix|contains|none|approx`；`proximity`（多 term 最小跨度，未知为 -1）；`bucket` 为排序键快照（5 元，便于回归比对）；`scheme` 为实际使用方案；`highlight` 由 .NET 计算、Dart 直接画。

约束：**`explain` 不参与排序计算**（关掉它排序结果必须完全一致）；`highlight` 覆盖标题 / 歌手 / 专辑 / 文件名，歌词高亮需要原文故只在 `snippet=true` 时返回；`start/end` 用 **UTF-16 code unit 偏移**（与 C# `string` / Dart `String` 索引一致，非 BMP 字符占 2 个偏移）；`explain` 默认只在 `debug` / 诊断请求里返回；`highlight` 由请求 `highlight: true` 控制（默认开）；字段名与枚举一一对应，**不允许**出现枚举外字符串（测试用 JSON Schema 校验）。

**指标接缝**：`search.query.ms{scope}`（直方图）、`search.plan.steps`、`search.step.candidates{kind}`、`search.step.skipped{reason}`、`search.escalations{kinds}`、`search.result.empty`、`search.explain.dropped`、`search.scheme{id}`、`search.capabilities.missing`。日志只记**结构化字段**（query 哈希、term 数、脚本分布、steps、耗时），不记原始查询串；诊断模式才落原文，遵守既有 `query_log_file.dart` 策略。

### 3.8 增量、并发、重建

**`rev` 计算规范（确定性、与算法解耦）**：`canonical = "rev1\n" + "n=" + normalizer_version + "\n" + "t=" + tokenizer_version + "\n" + "o=" + options_bits + "\n" + "T=" + len(title_norm) + ":" + title_norm + "\n" + "A=" + len(artist_norm) + ":" + artist_norm + "\n" + "L=" + len(album_norm) + ":" + album_norm + "\n" + "F=" + len(filename) + ":" + filename + "\n" + "y=" + sha256(lyrics_original_utf8) + "\n" + "x=" + sha256(lyrics_translation_utf8) + "\n" + "r=" + sha256(lyrics_romaji_utf8) + "\n" + "c=" + lrc_mtime + ":" + lrc_size + "\n"`；`rev = hex(sha256(canonical))[0..31]`（128 bit）。

- **长度前缀**防拼接歧义；UTF-8 编码固定；`scheme_version` **不进** `rev`（它不影响索引内容）。
- **去重 / 截断 / token 预算**属"切分产物"，任何改动必须递增 `tokenizer_version`，否则 `rev` 不变、旧词元残留。
- `rev` 不依赖 mtime：内容没变而 mtime 变了 → rev 不变 → 不重建。
- 由 scanner 写 `tracks.content_rev`；无该列时 indexer 现场算（正确但慢，记日志）。
- `rev` 一旦冻结只允许**追加字段**（`rev2` 另起），不许悄悄改 canonical 格式。

**构建与刷新状态机**：磁盘索引状态 `ABSENT` / `READY(gen, manifest)` / `CORRUPT`（只有 `READY` 可查询）；写任务状态 `IDLE` / `BUILDING` / `REFRESHING` / `COMPACTING` / `CANCELLING` / `FAILED`（同一索引同时最多一个写任务）。三条硬约束：**查询永远可用**（刷新 / 压缩期间读者继续用最后一次提交的快照）；**未提交不可见**（段先写后提交，没有 Manifest 指向的字节等于不存在）；**一个写者**（进程级锁拿不到就只读，返回码 4）。

- **全量构建（BUILDING）**：取写锁 + 版本锚自检 → 新建 `search-<N+1>.eraindex.tmp` → 流式读 `library.db`（512 曲/批 → 并行分析 → 单写者累积）→ 每 64MB / 16k doc 刷段 → 收尾一次提交（Manifest → fsync → 槽 → fsync）→ 原子替换 `CURRENT` → 旧世代进删除队列（宽限期后删）。**只在收尾提交一次**，中途取消等于什么都没发生；**不可断点续传**；进度 `phase = scan | analyze | write`。
- **增量刷新（REFRESHING）**：前置 `READY` 且版本锚一致，否则升级为全量。打开 Manifest → 从 `docmap` 建 `seen: track → rev`（50k 曲约 1MB 内存）→ 流式扫 `library.db` 逐批比较 `content_rev`（相同则零内容读取）→ 每 **128 曲一批**（分析 → 旧 doc tombstone → 追加新段）→ 提交 `gen + 1` → **扫描完整成功后**才处理"索引有、库无"的删除 → 更新 `pending_writes / pending_deletes`，必要时触发压缩。单曲判定：`rev` 不存在→新增；相同且在 `seen`→跳过；不同且在 `seen`→旧 doc tombstone + 写新 doc；不在 `seen`（索引有库无）→ tombstone + DocStore 标记删除（仅完整扫描后）。**删除安全**：只在"库扫描完整成功 + 曲目数 > 0"时执行（防磁盘瞬断 / 库被临时清空导致整库被 tombstone）；单曲分析异常记 `errors++` 并跳过，错误率 >1% 或 >100 曲则中止；取消在批次边界生效，**已提交批次保留**，`gen` 不回退。
- **压缩（COMPACTING）**：触发为死行比例 ≥20%、段数 ≥24 或后台空闲且距上次 ≥24h；选同层最小若干段，输入 ≤ `2×S`（约 160MB）；产出向同一世代文件追加合并后的新段，新 Manifest 只列活段；旧段字节成为垃圾（单文件不可原地删除）；提交后旧段不再被查询；垃圾比例 >30% → 排一次全量重建。**全量构建收尾压缩例外**：`BuildCompactor` 走 `Merger.MergeToNewGeneration`（未合并段原样复制 + 合并段写进新世代文件），提交后原子切换 `CURRENT` 并跳过 `defrag`。合并**不可断点续传**，要么整体提交要么整体丢弃。
- **取消与失败**：`era_index_cancel` 是协作式取消，检查点每批 128 曲 / 每 4MB 写入 / 每 100ms；写 Manifest / 提交槽的几毫秒内**不响应取消**；已提交批次保留；全量构建取消 = 删工作文件、`CURRENT` 不变；返回任务码 7，重复 cancel 无副作用。失败分类：读库失败 → 中止且**不做删除**；单曲异常 → 跳过并累计；磁盘满 / 只读 → 中止、未提交丢弃；Manifest / 槽写失败 → 旧槽继续有效；`CURRENT` 替换失败 → 旧世代继续服务；合并失败 → 旧段继续服务；打开时 CRC 失败 → 尝试另一槽 / 上一世代，都失败 → 重建。
- **恢复矩阵（按崩溃点）**：写数据段中 → 忽略尾部字节；写完 Manifest 未写槽 → 回到旧 `gen`（新 Manifest 成垃圾）；写槽中撕裂 → 槽 CRC 失败回退另一槽；槽已 fsync → 新 `gen` 可用；`CURRENT` 临时文件写入中 → 旧世代；替换后 → 新世代；旧世代删除中 → 旧文件残留、后台清理；合并中 → 旧段继续服务；全量构建中 → 忽略工作文件。
- **版本闸门**：`index_format` / `normalizer_version` / `tokenizer_version` / `options_bits` / `data_pack_id` / `capabilities` 任一与 Manifest 不符或无法解析 → **旧索引立即作废（不读取）**，走全量构建；失败则保持 `LIKE`，不尝试兼容、不回退旧文件。**`scheme` 不符不重建**（只影响查询）。
- **并发与缓存键**：写永远单写（进程级排它锁），全量写新世代 + 更新 `CURRENT`；读持 `(gen, manifest)` 快照、无锁、后台构建不阻塞读；缓存键 `hash(query, scope, limit, cursor, totalMode, explain, highlight, snippet, scheme, gen)`（少一项就会串页 / 串诊断开关）；`gen` 变化（每次提交 +1）→ 清结果缓存 + 清纠错候选缓存。没有 `VACUUM` / `checkpoint` / `optimize`：**物理空间回收只发生在全量重建**。
- **统计与词表维护**：EraStore 把统计变成**段的属性**——`n_docs` / `doc_count` / `total_len` 在每段 `Stats`（段写入时更新，查询按活段求和）；每词 `df` / `block_max` 在词典条目（段写入 / 合并重写）；纠错候选每次查询实时扫词典前缀区间；`reading_complete_ratio` 只影响诊断。**没有 `hot_terms` / `vocab_meta` / `stats_dirty`**，不存在"统计落后于内容"的窗口。
- **多实例与文件锁**：写任务对 `<index-dir>/.write.lock` 取进程级排它锁（POSIX `flock` / Windows `LockFileEx`），5s 取不到 → 只读模式；读任务不需要锁；全量切换用新世代文件 + 原子替换 `CURRENT`（POSIX `rename` / Windows `ReplaceFile`）；Windows 上旧文件仍被 mmap 导致删除失败只推迟不报错；网络盘 / 只读介质 mmap 或锁不可用 → 禁用索引降级 `LIKE`；世代回收只在新 `gen` 提交且宽限期（≥2 个 `gen`）后删除。与 SQLite 的关键差异：增量**从不替换文件**（只更新提交槽），只有全量重建才动 `CURRENT`。
- **与 scanner（`library.db`）的契约**：索引器**不访问音乐文件**。需要 `tracks.id`（= md5(path)，缺失则拒绝构建）、`title/artists/album`（缺失按空串）、`lyrics`（缺失按空）、`lyrics_lrc` / `lyrics_lrc_trans` / `lyrics_lrc_romaji`（缺失按"无侧车"）、`lrc_mtime` / `lrc_size`、**`content_rev`**（缺失则退回应用侧哈希，记 warn）。`content_rev` 必须覆盖所有影响索引内容的字段；索引器**不**修改 `library.db`，查询期只在 `snippet=true` 时以只读连接取歌词片段；列名 / 语义变更属跨模块契约变更，必须先改 scanner 与本文档再改索引器。

### 3.9 降级矩阵（任何一行都不能抛到 UI）

| 条件 | 行为 | 用户可见 | 恢复 |
|---|---|---|---|
| 总开关关闭 | 不加载原生库、不查询 | 降级为 `LIKE` | 设置页开启 |
| 索引缺失 | 后台构建；查询走 `era_search_fallback` | 结果可用但较弱 | 构建完成自动切换 |
| `schema` / `normalizer` / `tokenizer` 不符 | 旧索引作废（不读取）+ 后台全量重建，重建期走 `LIKE` | 短暂降级 / 无感 | 重建完成 |
| `scheme` 不符（能力仍满足） | **不重建**，按新 scheme 查询 | 排序可能变化 | 无需动作 |
| 文件损坏 | 隔离坏文件 → 全量重建 → 降级 `LIKE` | 短暂降级 | 自动 |
| 磁盘满 / 只读 FS | 中止构建、删 tmp；查询走 `LIKE` | 短暂降级 | 用户清理后重试 |
| 原生库缺失 / 加载失败 | 降级 `LIKE` | 弱结果 | 重装 / 修复包 |
| 构建进行中（版本已变） | 查询走 `LIKE`；**不读旧索引** | 短暂降级 | 构建完成自动切换 |
| 查询超时（> 预算） | 返回已完成步骤结果 + `partial=true` | 结果略少 | 下次查询 |
| 单步候选超预算 | 跳过该步（`skipped{reason=budget}`） | 可能少召回 | 调 scheme |
| 迭代器构造错误（不应发生） | 该步返回空，不中断整个查询 | 无感 | 修编译器 |
| `track_id` 已不在 `library.db` | 结果侧过滤（不删索引，等增量回收） | 无感 | 增量 |
| 查询期间 `gen` 变化 | 本次结果照常返回，缓存不写 | 无感 | — |

> 桌面端特有：**构建期间 UI 仍可查询**——版本一致的手动重建可读旧世代；版本变更时旧索引作废、查询走 `LIKE`。两种情况都不允许"重建时搜索框不可用"。

### 3.10 可观测性与诊断

诊断命令（复用 `Program.cs` 的 CLI，只读不改索引）：`plan`（打印 QueryPlan：steps / budget / est）、`query --explain --limit`、`stats`（n_docs / 各段体积 / 版本锚 / 死行比例）、`header [--check-license]`、`facets --field 0x01 --top 50`（词条 + df）、`revdiff --library`（rev 不一致曲目）、`health`（版本 / CRC / 段哨兵泄漏 / 段数）、`verify`（全量 CRC）、`schemes`（能力 / 可用方案 / 降级链）、`metrics --json`（本进程快照，不上传）。诊断输出为 JSON / 表格而非 SQL：`seg_sep_leaks = 0`、高频词分布（`field=0x01 term='晴天' df=2143`）、`reading_complete_ratio = 0.87`、增量健康（`pending_writes / pending_deletes / dead_ratio / segments`）。

健康报告（设置页「索引状态」）：全部版本锚（`index_format` / normalizer / tokenizer / scheme / `data_pack_id` / `options_bits`）、曲目数、段数与死行比例、体积（`liveBytes` / `fileBytes` / `garbageBytes`）、上次构建 / 合并时间、`pendingWrites` / `pendingDeletes`、失败步统计、最近 10 条空结果查询的 `explain` 摘要、各置信度曲目数（`high / medium / low / none`）。

**指标目录**（命名 `search.<area>.<name>`，标签只允许低基数维度 `scheme` / `scope` / `reason` / `code`）：构建 `search.build.{docs, changed, deleted, errors, truncated_lyrics, duration_ms, rss_peak_mb, segments}`；索引（gauge，来自健康）`search.index.{live_bytes, file_bytes, garbage_ratio, dead_ratio, dict_bytes, postings_bytes, positions_bytes, docstore_bytes}`；查询 `search.{open_ms, first_query_ms, query.duration_us, query.empty, query.partial, query.clamped, query.error, query.fallback, query.degraded}`；执行 `search.step.{ran, skipped, candidates}`；`search.cache.{hit, miss, evict}`；`search.response.bytes`。规则：counter 只在进程内单调（重启归零，不做持久化累计）；histogram 单位统一（耗时**微秒**，字节 byte）；**禁止高基数标签**（不放查询文本 / `track_id` / 文件路径 / 用户名）；延迟只统计成功响应；**不允许用 pooled 指标对外报告**（pooled 只进诊断 JSON）。

**日志规范与隐私**：级别 `error`（索引损坏、数据包缺失、内部错误）/ `warn`（降级、单曲分析失败、锁冲突）/ `info`（构建开始结束、方案降级）/ `debug`（计划、步骤、预算，仅诊断开关）；每条固定字段 `ts`、`level`、`event`、`gen`、`scheme`、`code?`、`ms?`；**禁止**写查询文本、`track_id`、歌词、文件路径、用户名；查询文本只进本地 `query_log`（用户可选、可清空、不随包分发）；轮转单文件 10MB × 3；`explain` 默认关闭；崩溃转储不含查询与路径。

### 3.11 逻辑下沉 .NET：职责边界与迁移清单

**原则**：Dart 只做三件事——把用户操作变成请求、调用 FFI、渲染结果；凡涉及"搜索是什么"的判断一律在 `app/core/indexer`。

| 现有 Dart 文件 | 去向 | 契约变化 |
|---|---|---|
| `search_index.dart` | 保留组装 / 解析；常量与 scope 决策移到 C# | 请求加 `scheme` / `cursor`，响应加 `next` |
| `search_highlight.dart` / `search_highlight_pinyin.dart` | 删除，改由 C# 返回 `highlight[]` | 响应新字段 |
| `search_lyric_snippet.dart` | 移到 C#（查询期只读取 `library.db`，按证据截取） | 响应加 `snippet` |
| `script_ranges.dart` | 删除（只保留 C# `ScriptRanges`） | — |
| `query_log.dart` | **写文件仍在 Dart（IO / 隐私）**；计数由 C# `explain` 提供 | 字段来源改为 C# |
| `search_models.dart` | 保留（纯映射） | 加可选字段 |
| `library_store_pager.dart` | 保留展示；翻页改 `next` 游标；需要"共 N 首"时显式传 `total=capped` | 请求 / 响应 |
| 曲库 `LIKE` 回退（Dart 拼 SQL） | 移到 C# `era_search_fallback`（读 `library.db`，参数化 LIKE + 字段权重） | Dart 不再拼 SQL |

实现约束：NativeAOT **不能用反射扫描**注册表（`ISchemeRegistry.BuiltInSchemes` 编译期显式列出，新增算法 = 加一行注册）；歌词片段不复制进索引（查询期只读连接打开 `library.db`，`busy_timeout=1s`，带缓存，失败 / 锁冲突返回 `snippet=null` 不报错）；读音高亮由 C# 用与索引完全相同的分析器重新分析该字段文本，得到"第 i 个音节 ↔ 字符区间"映射，归一化改变长度时退化为"只高亮字面命中"，不猜；下沉后把"删除的 Dart 文件"列为验收项。

**Dart DTO 收敛清单（与附录 D 一一对应）**：`SearchRequest`（`api=2`、`query`、`scope`、`limit`、`cursor?`、`total`、`explain`、`highlight`、`snippet`、`scheme?`、`filter?`；`toJson` 省略 `null`，布尔显式写出便于日志复现）；`SearchResponse`（`api`、`gen`、`scheme`、`schemeRequested`、`items`、`total`、`totalExact`、`partial`、`clamped`、`queryTruncated`、`restart`、`next?`、`trace?`、`timings?`；未知字段忽略）；`SearchItem`（`trackId`、`score`、`explain?`、`highlight?`、`highlightTruncated`、`snippet?`；`score` 只在诊断页展示）；`Explain`（`version`、`kind`、`field`、`fieldId`、`matched`、`total`、`coverage`、`exact`、`proximity`、`positioned`、`bucket`（固定 5 元）、`bm25`、`lexicalSources`）；`HighlightRange`（`field`、`start`、`end`、`mode ∈ literal/reading/initial`，UTF-16 偏移）；`Snippet`（`field`、`text`、`ranges`（相对 `text`）、`truncated`）；`Trace`（`steps`、`skipped`、`truncated`、`deadlineHit`，仅 `explain=true` 时非空）；`SearchError`（`code`、`message`、`retryable`、`detail`，不直接抛给 UI）；`IndexHealth` / `IndexProgress`（见 D.6）。解析规则：枚举用 `fromWire`（未知值 → `unknown` + 一条 warn，不崩溃）；`explain` / `trace` / `snippet` 为空时**不构造对象**；`next` 不解析、不拼接；`items` 顺序即展示顺序。

**握手与版本绑定**：启动时 `era_search_api_version() == 2` 且 `payload.api == 2`；不一致则**不调用 run**，直接走 `era_search_fallback` + 设置页提示；打包脚本把 native 版本写进 `app/lib/services/search/search_api.dart` 的 `kSearchApiVersion = 2`（必须与附录 D 一致，契约测试 C13 覆盖 `api=1`）。

**错误 → 行为**（全部在服务层收敛，不把异常抛给 Widget）：码 1 → 记日志 + 本次返回空并提示"搜索暂不可用"；2 → 触发后台构建 + 本次 `fallback`；3 → 删除索引重建 + 本次 `fallback`；4 → 200ms 后重试一次，仍忙则 `fallback`；5 / 6 → `fallback` + 一次性 toast（不阻塞播放）；7 → 静默；8 → 记日志 + `fallback`，不显示堆栈。

**分页 / 状态字段的 UI 语义**：`restart=true` → 清空列表按同一请求从第一页重查（**不追加**）；`next=null` → 停止加载更多；`partial=true` → 列表照常展示 + 底部"结果可能不完整"；`clamped=true` → 提示"仅显示前 10000 条"；`queryTruncated=true` → 不提示；`total=-1` → 不显示"共 N 首"；`totalExact=false` → 显示"10000+"。

**必须删除的代码**：`search_highlight*.dart`、`search_lyric_snippet.dart`、`script_ranges.dart`、`kSearchIndexRankLimit` 等语义常量、`minExact` / `candidateCap` / `fuzzy` / `ranking` / `engine`、Dart 侧 `LIKE` 拼 SQL。验收命令（本地跑，不进 CI）：`rg -n "minExact|candidateCap|fuzzy|ranking|engine=" app/lib`、`rg -n "pinyin|initials|script_ranges|search_highlight|lyric_snippet" app/lib/services/search`、`rg -n "LIKE .*tracks|SELECT .* FROM tracks" app/lib`——只允许出现在 `search_models.dart` 的枚举字符串与注释里，其它命中一律视为"逻辑漏回 Dart"，PR 不合并。

---

## 4. 重构纪律（十条硬规则）

> 前面是设计，这里是**纪律**。任何一条破了，重写就会变成第 24 批补丁。

1. **规格先行，代码第二**：先定 `SearchSpec v1`（归一化、切分、方案声明、计划、桶序、预算）再改代码；规格里每个数字都要能追到"证据"（bench / 真实库 / 外部参照），不能追到"感觉"。
2. **唯一实现，逻辑全部在 .NET**：召回 / 匹配 / 排序 / 高亮 / 片段 / 分页 / 陈旧过滤 / 归因只允许在 `app/core/indexer` 存在一份；Dart 侧出现同类算法即架构违规。
3. **算法插件化，方案层组合**：新增算法 = 新增一个 `I*` 实现 + 可选注册进新 scheme，**不改动已有 scheme 的行为**；已有 scheme 的 golden vectors 是它的"行为合同"，改动必须显式升级 scheme 版本并附回放 diff。
4. **能力协商，不满足则降级**：索引声明 `capabilities`，scheme 声明 `requires`；交集不足自动落到 `degradeTo`，不允许"运行到一半发现列不存在"。
5. **不复古，成对升级**：Dart 与 native 同包同版本、靠 `era_search_api_version()` 握手；`api:2` 可增删字段、改名、换语义，但**不保留 `api:1`、不保留旧符号、不读旧索引**；每次换代附 JSON Schema + 契约测试。
6. **排序只有一个入口**：`SearchRanker` 是唯一排序点，输入只有 `Evidence`；禁止"先排序、再后处理重排"的旁路（进 code review 清单）。
7. **任何放宽都必须先有负例**：新增 step / 放宽门控 / 新增算法，必须先有"库里没有这个字 → 必须返回空 / 不得整库命中"的断言。
8. **阈值必须是相对量或可证明的绝对量**：新常量要么是 `df/N` 相对量，要么有真实库数据支撑（例如"≥4 字符才允许 1 错"有 Typesense / ES / Lucene 三方一致），不接受"先设 3 试试"。
9. **文档债不并存**：旧审计文档转为"问题台账（只记录已发生的事实）"，新文档是"目标与迁移（只记录要做什么）"。
10. **不重复造轮子，也不引入服务**：成熟引擎只借**规则与参数**（分桶、词长阶梯、min-match、有界合并），不借代码；已评估否决的项（自研倒排 / WAND / 换打分器 / 全局 df 门控）不要重开。

---

## 5. 迁移路线（S0–S4，每步独立验收）

> **发布门**：S1 / S2 只进内测通道，**正式包从 S3（EraStore）起**。若确需提前发正式版，S1/S2 只能沿用当时的 v7 索引（它是"当前"，不是"旧版兼容"），且必须在下个版本完成 S3；不允许把 SQLite 搜索长期留在正式包里。

### S0 — 立规格与基线（不改行为）

产出：`SearchSpec v1`（归一化 / 切分 / 方案定义 / 计划 / 桶序 / 预算）+ scheme 注册表；**golden vectors**（`tests/vectors/` 覆盖 `Analyze / Plan / Rank` 三层，每条给"输入 → 期望结构"而不是"期望字符串"，避免把存储细节固化进测试）；**歌词分布统计**（真实库每层行数 p50/p95/p99/max + 行级去重率，用来校准 V6 护栏）；**回放 harness**（从桌面端真实查询日志生成 `(query, top-k)`，作为新旧对比唯一主线；日志不足时用 bench 语料派生补齐）。

验收：规格评审通过；回放 harness 能在旧实现上跑出基线 JSON。失败处置：无（纯文档 / 测试）。

落地：`replay run` / `replay corpus` / `replay sample` / `lyrics stats` 均已实现并跑通（真实库 117 首 / 查询日志去重 15 条，重复运行 ids 与 queries hash 完全一致；`replay sample` 兼容桌面端真实日志键、固定 14 条 + 频次加权确定性抽样、日志不足时按 `sha256(track_id)` 派生补齐并标 `derived`）；`SearchSpec v1` 已成文于 `docs/search-spec-v1.md`（S1 起唯一规格来源，迁移顺序仍只认本文 §5）；负例对照基线 `tests/NegativeBaselineTests.cs` 落地；qbench quick 3k 基线已跑（仅日常基线，非正式 30k / 50k）。仍未做：正式 30k / full 档基线、真实库歌词分布（48,759 首真实库不随仓库分发）。

### S1 — 行为等价重构（**改动最大、风险最低**）

把"六趟 + 短路 + 常量"重排成"Plan + Evidence"，**但保持输出 top-k 逐条字节一致**；桶序此阶段**不启用**（仍按趟次顺序合并），只把结构拆开。任务：`SearchPolicy`（承接全部现值，默认数字一个不改）→ `QueryTerm / Step / Evidence / QueryPlan` 类型 → `PlanCompiler`（复刻六趟 + 丢词 + 容错）→ `PlanExecutor`（跑当前 v7 存储，保留旧合并顺序）→ **删除旧六趟直连代码**（直接替换，不留双引擎 / 开关）→ 等价性回放脚本 → **ABI v2**（`era_search_*` 句柄 + `api_version` + JSON Schema，含 `scope=lyrics`；删除全部 `indexer_*` 符号）→ Dart FFI 适配 v2（同包升级，删除旧字段）。

验收：3 个语料（400 合成 / 3k quick / 真实库子集）× 全部固定查询 + 回放集，**top-k 与 S0 固化的 baseline JSON 逐条相同**（含 `trackId` 顺序与内部计数）。对照对象是**基线文件**，不是保留旧实现——旧代码已删除。`scope=lyrics` 与 `typo2` 没有旧基线，S1 只做"不崩溃 / 不越界"冒烟。失败处置：**不进入 S2**，修复后重跑等价性（不提供运行时回退开关）。

落地（等价性 `changed=0` / queries hash 一致）：400 合成 / 57 条；3k quick / 214 条；400 派生 / 64 条。`scope=lyrics` 已落地（六趟表达式统一加歌词列外过滤，单 CJK 字返回空计划，缓存键区分 all / metadata / lyrics，N21 / N24 转绿）；`replay compare` 逐条比较完整 ids 数组（任何增删 / 名次 / 空态变化退出 1）；Plan 向量 45 条 + `SearchPlanTests` 覆盖默认值快照、丢词重排、fuzzy / CJK 容错、lyrics 列裁剪与端到端；ABI v2 与 Dart FFI v2 落地（旧符号 `nm -D` 零残留，`api:2` 请求 / 响应 / 错误，旧字段出现即错误码 1）；同 3k 索引复测 pooled P50 2.66 / P95 5.48 ms（与改动前 2.86 / 5.32 差值在噪声量级）。两处实现层输出中性差异（不影响 top-k / pass 计数）：所有丢词表达式为空时不再做字段亲和度探测；CJK 容错变体在计划期预编译。

> 这一步是"重写"与"打补丁"的分水岭。跳过它直接改语义，就永远说不清"变好还是变坏"。等价性允许"排序相同但内部结构不同"，**不允许**"差一条然后解释为噪声"。

### S2 — 桶序上线（不重建索引）

任务：`Ranker`（kind → coverage → field → bm25 → docId）；`kind` 判定；回放 diff 报告（每条查询 top-10 变化 + 原因）；`ISchemeRegistry` + `default@1` / `fast@1`（无 legacy 方案）；负例集扩到覆盖每个 kind；`recall@1`（含 `typo2` / `scope=lyrics`，复用注册表与 matcher）。

验收：NDCG@10 提升或持平；负例零回归；P95 不明显变差；`kind` 归因与人工抽样一致；`scope=lyrics` 与 `typo2` 的负例（N21–N24）全绿；三个方案各自的向量全绿。失败处置：不合并、不发布；修复后重跑回放与向量（不提供 `legacy` 回退方案）。

落地：`SearchRanker`（`Evidence(Kind, Field, Coverage, Exactness, Positioned)` + `Candidate`，比较器 7 键，`SearchSession` 改为"按 track 收集证据 → 合并取最高 kind → 一次桶序 → 切片"，唯一排序入口）；rank 向量 30 条覆盖 10 个 kind 的全序与次级键；scheme 向量 20 条断言 `minimal ⊆ fast ⊆ default ⊆ recall`；请求 `scheme` 解析 / 回显与缓存键接线，`s1-compat@1` 退役；真实库回放 changed=0 / identical=true；`recall@1` 启用 `typo2`（有界 Damerau ≤2、词长 ≥7、扫描上限 20000；`pikasonax` → `pikasonic`：default@1 命中 0、recall@1 命中 3）；`explain` / `trace` / `highlight`（前 300 条、UTF-16 半开区间、每字段 ≤32 段 / 最多 4 字段）/ `snippet`（≤512 UTF-16，前后各 24 字符窗口）/ 陈旧 id 过滤 / `era_search_fallback` / `era_search_decorate` 全部落地；Dart 侧删除 `search_highlight*` / `script_ranges.dart` / `search_lyric_snippet.dart`。

S2 的**已知近似**（v7 无 DocStore 原文的必然）：`field` 只能按 `FieldFamily` 保守映射（S3 已合一，精确度复核生效时 `field == resolvedField`）；`exactness` 只有读音趟有真实档位；`fast@1` 与 `minimal@1` 共用 lexical 步骤（`minimal@1` 也会带 prefix 变体，影响面仅"降级链终点"）；`explain.matched/total` 以计划词元计；`phonetic-lyrics` 仍由 `pinyin-loose` 的歌词列覆盖、不单独成步；typo2 依赖索引词表、空词表时该步返回 `null`；步骤门仍是 `MinExact` 短路，`StepDominated` 当时尚未启用。

### S2.5 — 逻辑下沉 .NET（与 S2 并行，不依赖 EraStore）

任务：`highlight[]` 由 C# 计算（与 Dart 现实现逐条对比一致）；歌词片段下沉（查询期只读 `library.db`，失败返回空片段）；陈旧 `track_id` 过滤下沉（`options_json.libraryDb` → 返回时按 `tracks` 回查，缓存保留原始 top-k，库不可读失败开放）；分页与 `total` 下沉（请求解析不透明 `base64url(32B)` 游标与 `total=none|capped|exact`，非法值 → 码 1；`next` 取本页最后一条在同一全序里的位置；`restart` 仅由 gen / scheme 失配或位置消失触发；分页 / 计数请求每步召回取同一候选集以保证跨页排序不漂移；缓存键加入 `cursor` 与 `total`）；删除 Dart 高亮 / 片段 / 脚本文件（`era_search_decorate` 按页补装饰，上限提升到 300）；`era_search_fallback` 落地（匹配集合与旧 Dart LIKE 完全一致）。

验收：Dart 侧不再出现任何"搜索语义"代码；`dart analyze` 0 issue；高亮 / 片段与旧实现一致率 100%（先对比后删除，不允许"删了再说"）。

### S2.7 — EraStore 原型（前置验证，约 10 个工作日）

存储已定 EraStore，S2.7 不是选型而是**提前把格式风险打掉**：用 50k 合成语料跑通写 → 读 → 查询，拿到第一组真实数字；原型不进发布包，但代码结构按正式模块写（后续直接演进，不重写）。

PR 序列（P0 varint / CRC32C / 块编解码 / 端序 → P1 DocStore + 词典读写 + `dump`（3 首小曲逐字节一致）→ P2 倒排 + 位置 + tf 位图 + 跳块 → P3 Manifest + 双提交槽 + open / 恢复 → P4 `Term/Prefix/And/Or` 迭代器 + `Advance` → P5 `PhraseIter` + `positioned` + `seg_sep` → P6 合成语料 + 流式构建 + 进度回调 → P7 合并 + tombstone + 垃圾统计 → P8 CLI `dump/verify/stats` → P9 `NaiveIndex` 差分（10k 随机查询，top-20 顺序逐条一致）→ P10 模糊 + 三阶段崩溃注入 → P11 引擎基准 JSON）。要求每个 PR < 500 行、自带单测、不新增 NuGet 依赖、整数显式端序、格式类 PR 附"字节级"测试、性能类 PR 附前后 JSON。**砍线规则**：超出 10 个工作日先砍 P7（合并）与 P11（完整基准），**P9（差分）与 P10（崩溃）不能砍**——它们决定后面 S3 敢不敢切。

归档结论（T2.17）：完成状态——T2.13（quick + 30k 短歌词可建 / 可读 / 可查；full 未跑）、T2.14（六类各 300 查询 × 4 段完整序列逐条对拍）、T2.16（`bench/erastore/out/` 八份 JSON）、T2.17（本节）；T2.15 部分（50k 长歌词档与"≤0.75×"比值待 S0 基线）。quick 实测（5,000 doc / 3 段 / 12 字段族）：索引 6,200,917 B（1,240 B/轨），positions 占 46.2%，构建 0.49 s / 峰值 RSS 97.2 MB，open 冷 3.54 ms / 热 0.04 ms / 首查 1.23 ms，存储层查询 pooled P50 0.02 ms / P95 0.06 ms，合并 2 段、死行 8.00% → 0.00%。30k 实测：索引 36,099,278 B（1,203 B/轨），positions 占 47.0%，构建 1.52 s / 峰值 RSS 118.7 MB，open 冷 4.00 ms / 热 0.06 ms / 首查 1.43 ms，pooled P50 0.08 ms / P95 0.37 ms。

**已知限制（S3 必须处理）**：① **full（50k 长歌词）未跑**（`PROFILE=full` 是 20–40 行 × 12 层全开的最坏情况，受仓库红线约束须分段执行并显式 `ALLOW_LONG_BENCH=1`）；② **`Manifest.MaxSections = 64` 是硬顶**——每段写 5 个 section ⇒ 最多 12 段，写入侧不校验、读取侧 `Manifest.Parse` 超限抛 `InvalidDataException`，即**超限会写出打不开的索引**；S3 必须三选一（按已知总数自适应段大小 / 把 Dict+DictIndex 合并为 4 段/段 ⇒ 16 段 / format v2 提高 `MaxSections`），并在 Builder 侧加**构建期硬校验**，宁可构建失败也不产出不可读索引；③ **positions 占约 63%**（只对可选音译层免位置，`PinyinLyrics` 必须保留位置：5k eval 两条一起免位置 ALL P@1 0.973→0.838）；④ **`NoPositionFields` 的语义必须写进 explain**（无位置字段 `PhraseIter` 降级为纯交集并置 `Positioned=false`，不是"不匹配"；混合合并按 term 归一：任一条目无位置则整词条丢位置；一段所有词条都免位置时 Builder 不写 `Positions` section，`StoreReader` 视为空位置块，`DocStore` / `Dict` / `DictIndex` / `Postings` 仍必须存在）；⑤ **GC 配置只在 bench 生效**（`System.GC.ConserveMemory=9` / `Gen0Size=2 MB` 写在 bench 的 `RuntimeHostConfigurationOption`，生产 NativeAOT 是否等效需在 S3 复核，否则 30k RSS 回落到约 154 MB）；⑥ **体积比值尚不可判**（合成语料数字不能与现网 SQLite 382.5 MB / 30k 直接相除，≤0.75× 只能用 S0 同语料同查询集基线判定）；⑦ 差分只到存储层（桶序 / 打分 / top-k 属 S3 的 Ranker）；⑧ 合并是整段重写；⑨ 纯构建无 Stats / Tombs（footprint 中为 0 属预期）。

进入 S3 前必须补四件工程项：**段数 / 段字节硬校验**、**full 档分段实测**、**NativeAOT 下 GC 配置复核**、**S0 同语料基线**。

### S3 — 索引落地：EraStore（需要重建，风险最高）

> S3 的合并条件不是"功能做完"，而是 **§8.0 的七个相对指标全部达标**；每个体积相关子任务（V1–V7）必须单独给出"相对现状"的实测比值。存储只有一个实现：**EraStore**；SQLite 仅保留"只读 `library.db`"。

任务：移除搜索路径上的 SQLite / FTS5（`FtsStore.cs`、SQL、`fts5vocab`、PRAGMA 全部删除，`library.db` 只读访问保留）→ DocStore 归一列 → 段写入 + 词典（前编码）+ 倒排（Δvarint + 128 块）+ 提交槽 → 切读路径到 EraStore → 派生列策略（V4 歌词拼音默认写、`initials_lyrics` 默认关）→ 歌词行级去重（V1）→ 可选音译层免位置（V2，`PinyinLyrics` 必须带位置）→ 歌词字段不建 unigram（V3）→ `lyrics_rom` 仅显式层写入 + 病态数据护栏（V5/V6：4096 唯一行 / 128 KB 每层）→ 首字母 bigram（`tokenizer_version+1`）→ 分层段合并 → 精确度 / 邻近度复核 → Manifest 写入 `capabilities` / `options_bits` / 版本锚 → 删除所有 v7 / FTS5 存储与写入代码路径 → **§8 实测门禁**（三份 JSON 与 S0 基线逐项对比）→ 全量重建路径（新世代文件 + `CURRENT` 原子切换，Windows 占用降级）。

**验收（功能 + 资源，缺一不可）**：

- `bytes_per_track ≤ 0.80×` 基线（EraStore 目标 ≤0.60×）；`open_ms ≤ 0.5×`（目标 ≤10 ms）；`first_query_ms ≤ 0.6×`；`query_p50 ≤ 0.35×`；`query_p95 ≤ 0.50×`；`rss_peak_build ≤ 0.80×`；`rss_query ≤ 60 MB`；
- 主路径（不落读音步）P50 ≤ 10 ms；带读音步的查询 P95 ≤ 35 ms；
- qbench 召回 / NDCG 不降；`rev` 增量在"只改标题不改 mtime"的构造用例生效；
- 旧版索引在启动时被删除并重建，**不存在读取旧索引的代码路径**；
- `lyrics_pinyin` 在**开启后**可用且音节级召回完整（V2 若启用必须在 `explain` 标记 `positioned=false`）。

> **2026-11-27 产品决策**：派生列（元数据拼音 / 歌词拼音 / 歌词首字母 / 歌词罗马音）改为**编译内置、默认关闭**，由设置页显式开启；关闭只写偏好、不强制重建。因此"默认配置下歌词拼音可用"的旧口径不再适用，改为"开启后必须保持音节级召回完整"。

失败处置：停发已构建版本，修复后删除索引重建（索引是派生数据，允许丢弃；不保留旧路径）。**不允许**用"关掉歌词拼音"来降低质量门禁。

落地结论：T3.0 / T3.3 / T3.4–T3.13 / T3.14 / T3.15（Linux）全部完成——搜索代码路径零 SQLite（召回 / bm25 / 读音分档 / explain / 模糊词表 / 命中计数全由 EraStore 完成），`FtsStore.cs` 与 `IIndexStore` / `WriteLegacyFts` 整体删除；`EraStore/Expression.cs` 解析 FTS5 MATCH 子集作为 EraStore 内部语法，`EraStore/Bm25.cs` 与 FTS5 `bm25()` 同口径（idf 下限 1e-6、k1=1.2、b=0.75、分数取负）；查询热路径改为 bitset 候选评估（逐 atom 位图 + 布尔树位运算，df = popcount）+ 单词 atom 预计算加权 tf + 固定大小 top-k，30k p50 从 33–38 ms 降到 **7.7–9.6 ms**、p95 从 71–92 ms 降到 **28.5–32.3 ms**；只读 mmap（`FileShare.ReadWrite`）使查询期匿名 RSS 不随索引体积增长；`Merger` 改流式 k 路归并，触发阈值校准为"死行 ≥20% 或段数 ≥24 且常态只归并小段"（30k 全量 40.5 s → 1 首脏曲增量 1.3 s）；全量构建按 200 曲分块流式分析，峰值 RSS 从近 1 GB 降到 150–175 MB；构建收尾自动 compact（`BuildCompactor`，预算 `clamp(构建耗时 × 0.30, 1 s, 15 s)`、最多 2 轮，30k 286 段 → 1 段，+7.0 s；取 0.30 的理由是构建是一次性后台成本而查询延迟每次都可见）；歌词预处理三件套（行级归一化去重 → 歌词字面列不建 unigram → 4096 行 / 128 KiB 每层护栏 + `oversizeTokens` 剔除 >255B 词条）在 30k 实测 live bytes **220.05 → 165.75 MB（−24.7%）**、`bytes_per_track` 7.34 → 5.40 KiB（0.42× 基线），查询质量 NDCG@10 0.986 → 0.985；真实库 117 首抽样歌词原文去重率 **21.8%**（译文 15.7%、音译 21.3%，护栏触发 0），T3.5 的"≥20%"达标；T3.4 默认关歌词首字母后 30k live bytes **128.5 MiB / 4.39 KiB 每曲（0.34× 基线）**，仅 `pinyin_initials`（`wan`）一题变化；T3.9 首字母 bigram（`wanzg → wa an nz zg`，段间隔 `#` 边界 token，拉丁 / 数字段不进首字母列）使 live bytes 134.78 → 135.37 MB（+0.44%），eval 逐项不变；T3.11 DocStore v3 归一列（`title_norm / artist_norm / album_norm`，`DocStoreWriter.Version 2 → 3`、`text_columns 3 → 6`，读取端只接受 v3）使 exactness / proximity 真正生效，5k narrow P@1 0.333 → 0.667、NDCG 0.710 → 0.833，30k 不降；DocStore v5 追加 `lyrics_digest`（归一化整行 FNV-1a 64、有序去重）支持歌词整行相等判定（`CurrentMetaVersion 4`）。逐轮回归快照与门禁数据见 gate 文档。

### S4 — 跨语言与非核心能力收口

任务与验收：T4.1 策展双语表（来源 / 许可证 / 权重，见 §5.5；负例集要求"无对应词必须空"）；T4.2 LRC 分层置信度 `layer_confidence`（低置信层不参与 `scope=all`，`scope=lyrics` 仍可搜）；T4.3 数据包 manifest + C#/Dart 同源校验（校验和不一致时拒绝启用并有明确提示）；T4.4 Dart 侧契约最终收敛（`dart analyze` 干净、无搜索算法残留）。

落地：T4.2 `LrcReader.ScoreLayers`（0–8 分 / 阈值 / U+FFFD 硬降级）+ DocStore v4 `layer_conf`（每层 2 bit）+ 来源位，`TokenizerVersion 5`，查询期 `LyricsMask` 按字段掩码（`scope=all` 低置信不参与、`scope=lyrics` 仍可搜、跨语言步 HighOnly），`explain.layer/confidence` 与 health `lyricsConfidence` 可见；T4.3 `data/manifest.json`（sha256 / bytes / license / unicode 版本，确定性重生成）+ `dataPackId` 参与重建判定，缺失基础表拒绝构建、可选表缺失按能力降级，`verify --data` 全量校验；T4.1 `data/lexicon_cross.tsv`（16 组双向、CC0-1.0、自建 seed 待人工复核）+ 加载期准入校验（6 列 / weight 0.50–1.00 / 来源与许可证必填 / 单字源禁止 / 每源 ≤4 目标 / 控制字符）+ 目标串按索引同构切成 token 短语；T4.4 审计确认 Dart 侧无搜索算法（`lib/services/search/` 只剩 FFI 组装、请求 JSON、响应映射、pass 计数与日志），保留的 `TracksDb` 三列 `LIKE` 是索引关闭时的既有列表过滤、不是索引搜索算法。

> S4 验收口径：跨语言负例通过；Dart 侧搜索算法代码清零；`lexicon_cross.tsv` 已登记来源 / 许可证（CC0-1.0，自建 seed）并在 `docs/acknowledgements.md`、`THIRD-PARTY-LICENSES.md` 留痕。**待人工完成**：§5.5 要求的 ≥10% 抽样复核与第二名评审签字。

### 5.1 依赖关系与并行度

```text
S0 ──▶ S1 ──▶ S2 ──┬──▶ S2.7（EraStore 原型；不阻塞 S2.5）
                   ├──▶ S3（EraStore 落地；无后端选择）
                   ├──▶ S2.5（逻辑下沉，可与 S2 并行）
                   └──▶ S4.2（LRC 置信度可独立于 EraStore 做）
S4.1（策展表）── 依赖数据 / 许可证，可与 S2/S3 并行
Dart 侧：S1 之后只改 FFI 契约与渲染，不参与召回 / 排序演进
```

### 5.2 分支与提交纪律

每个 T 任务一个 PR，**语义变更与重构不混在同一个 PR**；任何影响 `normalizer/tokenizer/schema` 的 PR 必须写明"触发重建"并附基准语料的体积 / 耗时 / 回放差异；任何影响 `scheme` / `policy` 的 PR 必须附"回放 diff + 负例结果"但不要求重建，新增算法不改任何已发布 scheme 的向量。**发布策略**：没有运行时回退开关，所以先在 beta / 内测通道跑满 §6.6 的矩阵与 §8 的门禁再进正式包；正式包发现问题只能**发下一版修复**（索引可删除重建），不允许"线上切回旧实现"。

### 5.4 S3 切换与重建计划（v7 → EraStore）

> 原则：**只重建，不迁移**。v7 索引不读、不转换、不双写；切换当天最坏情况是"索引不可用，搜索退回 `LIKE`"，而不是"读到两代语义混在一起"。

**重建触发**：首次启用索引 / 版本锚变化（normalizer / tokenizer / options / data_pack / format）/ 打开时 CRC 或 Manifest 损坏 / 垃圾比例 >30% / 用户点「重建索引」/ 索引目录不存在 → 一律全量构建；格式升级与锚变化不做局部迁移；段数 >64 优先合并、否则重建。

**前置（缺一不可）**：S2.7 的 P0–P11 完成且 §8.0 指标在 5k / 30k / 48.7k 三档都达标；附录 D.8 契约用例 C01–C24 全绿；三档语料各有 `baseline-<commit>.json` 且 `queries_hash` 一致；打包产物包含 EraStore 代码且 `era_search_api_version()==2`；设置页能展示锚、`gen`、`live/file/garbage` 字节。

**48.7k 首次构建策略**：批大小 512 曲/批（4 个分析 worker + 1 个写者）；段大小 16k doc 或 64MB 先到为准；**只在收尾提交一次**；进度每 50 曲或阶段切换回调（`phase=scan/analyze/write/commit`）；worker 用低优先级线程并每批 `yield`；中断不续传（取消 / 退出即删工作文件）；时间目标 ≤ **1.2×** 现状（48.7k 参考 ≈109s → ≤130s）；内存目标峰值 RSS ≤ **120MB**（超了先降批大小，不降功能）。构建期间搜索照常可用（走 `era_search_fallback`，UI 标"基础搜索"），播放 / 扫描 / 刮削不受影响。

**资源规则**：启动前要求可用空间 ≥ **3× 预估索引体积**（工作文件 + 旧世代 + 临时；预估用 `docs × 6KB`，48.7k ≈ 300MB → 要求 ≥900MB），不足 → 码 5 并保持 `LIKE`；构建 120MB / 查询 60MB 为硬门禁（32 位进程另行降级块缓存）；笔记本电量 <20% 且未充电 → 建议延后（可设置覆盖，不强制）；连续构建超 5 分钟且 CPU 100% → 暂停 30s 再继续；检测到 mmap / 排他锁不可用 → 禁用索引保持 `LIKE`。

**Go / No-Go 门禁**（切换前必须在 **5k / 30k / 48.7k** 三档各跑一遍，全部满足才允许进正式包）：

| 指标 | 门槛 |
|---|---|
| `bytes_per_track` | ≤0.80×（目标 ≤0.75×） |
| `open_ms` | ≤0.5× 且 ≤10ms |
| `first_query_ms` | ≤0.6× |
| `query_p50` | ≤0.35× |
| `query_p95` | ≤0.50× |
| `rss_peak_build` | ≤0.8× |
| `rss_query` | ≤60MB |
| 构建耗时 | ≤1.2× 现状 |
| 错误数 | 0（单曲分析错误按阈值） |
| 截断歌词 | 仅超护栏记录，且已打点 |
| 回放 | `overlap@10` / NDCG 不降；负例全绿 |
| 契约 | C01–C24 全绿 |
| 确定性 | 同输入连续构建两次，`verify` 通过且查询 top-20 一致 |

**失败与降级**：构建中取消 / 退出 → 删工作文件、`CURRENT` 不变，下次启动重试；磁盘满 → 中止删工作文件（码 5）；单曲异常 → 跳过并计数（>1% 或 >100 曲中止）；Manifest / 槽写失败 → 中止，旧槽有效；`CURRENT` 替换失败 → 旧世代继续服务；打开时损坏 → 归档一份 + 重建；两实例 → 写锁让第二个只读。**没有"切回 v7"这条路**：索引不可用时只降级到 `LIKE`。

**切换日清单**：T-7d 内测通道开索引、跑三档、收集 `health` 与回放；T-3d 冻结查询集、生成三档 baseline、确认磁盘空间；T-1d 在 48.7k 库连续构建 3 次并 `verify` + top-20 一致；T-0 合并 S3（正式包默认**不自动开启**，由用户设置页开启），观察构建成功 / `open` / P50/P95 / 空结果率 / `fallback` 比例；T+1d 内测扩大并检查错误码分布（1/3/5/8 应为 0）；T+7d 无异常保持默认、有异常发修复版（不提供运行时回退）。

**切换后 7 天观察（本地记录，不上传）**：构建成功率（应 100%）、`open_ms` / 首查、P50 / P95 与 `partial` 比例、空结果率（分 tag 对比切换前）、`fallback` 比例（长期降级说明构建 / 锁有问题）、错误码（1/3/5/8 接近 0，4 偶发可接受）、`live` 与 `file` 差值（垃圾比例）。

### 5.5 S4 数据包与跨语言治理

数据包（`data/`）**是索引内容的一部分**：包一变 `data_pack_id` 就变，索引必须重建。

**布局与 `data_pack_id`**：`app/core/indexer/data/` 下 `manifest.json` + `nfkc.tsv` / `accent_fold.tsv` / `variant_fold.tsv` / `kana_romaji.tsv` / `ja_readings.tsv` / `lexicon_cross.tsv`（S4 才启用）；`manifest.json` 含 `schema` / `name` = `archoera-search-data` / `version` / `unicode` / `generator` = `gen_tables@1` / `files[{name, sha256, bytes, license}]`。`data_pack_id = "sha256:" + sha256(规范化后的 manifest，去掉 id 字段)`；规范化 = 文件按 `name` 排序、字段顺序固定、UTF-8、LF、无尾随空白；构建时写进 Manifest，运行期只比对字符串；全量校验只在设置页「校验数据」或 `era-index verify --data` 执行。

**版本与重建**：任一 tsv 内容变化 → 新 manifest → 新 `data_pack_id` → 索引失效 → 全量重建；生成脚本变化但输出字节不变 → id 不变、不重建；Unicode 版本升级视为内容变化、必须重建并在发布说明写明；新增文件但仍进 manifest（若影响能力则升 id）；用户手动替换数据包**不支持**（启动校验失败 → 拒绝启用并提示重装）。**不允许**"偷偷换词表但复用旧 id"。

**校验**：构建期（生成脚本与索引器启动各一次）检查 manifest 存在且 schema 已知、每个文件 `bytes` / `sha256` 匹配、TSV 为 UTF-8 且无重复键 / 列数固定 / 单行 ≤4KB / 总行数 ≤上限、不允许空 term / 控制字符 / 字段内出现 `\t` `\n`；运行期只比对 `DATA_PACK_ID`（编译期常量）与 `Manifest.data_pack_id`，不一致 → 索引作废重建、不尝试读旧数据；数据包缺失 / 校验失败**不崩溃**，降级能力并给可操作提示。

**跨语言词表准入（`lexicon_cross.tsv`）**：列 `source_term \t target_term \t weight \t source \t license \t note`。规则：只收高置信对（专名 / 名词优先，不收虚词、代词、泛义动词）；**单字禁止**（单汉字不做跨语言展开）；每个 source 最多 4 个 target（按 weight 降序）；weight 0.50–1.00（跨语言步永远落最低桶，权重只影响桶内）；每 100 条至少 2 条"必须搜不到"的负例进 `tests/vectors/negative`；每行必须有 `source` 与 `license`（无来源直接拒绝）；人工抽样 ≥10% 并由第二名评审签字，争议条目退回。

**许可证与评审**：允许 **CC0 / CC-BY / Unicode License / Apache-2.0 / MIT / 自建**；不允许 GPL 系数据、NC（禁商用）、ND（禁改）——与本仓库 AGPL 分发和"可修改"冲突。每个数据文件在 manifest 里写 `license` 并在 `docs/acknowledgements.md`、`THIRD-PARTY-NOTICES.md` 登记；CC-BY 必须保留署名与链接；自建词表需在 PR 里说明来源与抽取方法（不接受"网上找的"）；词表 PR 必须附条数、去重后条数、抽样 20 条、负例、许可证。

**缺失与降级**：`lexicon_cross.tsv` 缺失 → 跨语言步不可用（`capabilities` 去掉 `cross_lingual`、`recall@1` 降级，不报错）；`ja_readings.tsv` 缺失 → 日文读音步不可用（去掉 `readings`，日文歌仍可按假名 / 罗马字字面搜）；`nfkc` / `accent_fold` 缺失 → **拒绝构建**（基础表不允许缺）；整个 `data/` 缺失 → 禁用索引走 `LIKE` 并提示重装。降级必须出现在 `explain` 与健康页（`missing` 列表），不能静默少召回。

### 5.6 LRC 分层置信度（T4.2）

歌词有三个来源：内嵌（`tracks.lyrics`）、LRC 侧车（原文 / 译文 / 音译）、用户编辑；质量差异很大，不能一视同仁进 `scope=all`。目标是**低置信层不污染全局搜索，但仍可在 `scope=lyrics` 里显式搜到**。

**层的定义**：`lyrics_embedded`（`tracks.lyrics`，无时间轴）、`lyrics_lrc`（`.lrc` 侧车原文，有时间轴）、`lyrics_lrc_trans`（译文侧车，与原文时间轴对齐才可信）、`lyrics_lrc_romaji`（音译侧车，**仅显式文件**、不自动生成）、`lyrics_user`（用户编辑，置信度最高但量少）。**同一层只保留一份**：内嵌与 LRC 原文同时存在时按置信度取高者，不双写、不拼接。

**置信度打分（0–8 分）**：≥80% 行有合法时间戳 +2；50–80% 行有合法时间戳 +1；时间戳单调递增 +1；原文 ≥5 行 +1；译文与原文时间戳对齐 ≥80% +2；侧车文件（显式命名）+1；**内嵌原文（用户自带主来源）基线 +3**；用户编辑 +2；重复时间戳 / 乱序严重 −1；替换字符 `U+FFFD` >1% −2；单行 >500 字符（疑似正文）−1。阈值：**≥5 高**、**3–4 中**、**≤2 低**。

> **+3 基线的原因**：原表只奖励"有时间轴 / 显式侧车"，而 `tracks.lyrics` 通常没有时间轴——几乎所有无 `.lrc` 的曲库都会被判低置信、整体排除出 `scope=all`，与"低置信只用于可疑层"的目标相反（实测 30k、`--index-lrc` 关闭时原本 30000 首全 low；加基线后恢复为"中"，eval 回到基线 NDCG 0.9827）。损坏（U+FFFD）、乱序、超长行等强负信号仍会压回低置信。

**置信度如何影响检索**：高 → `scope=all` 参与（落歌词桶）/ `scope=lyrics` 参与 / 读音参与 / 跨语言参与；中 → `all` 参与、`lyrics` 参与、读音参与、**跨语言不参与**；低 → **`all` 不参与**、`lyrics` 参与、读音参与、跨语言不参与。歌词永远不会产生 `title` / `exact` 桶。低置信层仍写入索引（否则 `scope=lyrics` 搜不到），只是查询期按 `flags` 过滤；`flags` 每层 2 bit（高 / 中 / 低 / 无），DocStore 里只占 6 bit；`explain.layer` 与 `explain.confidence` 必须可见，`trace` 记录被过滤的层。

**LRC 解析规则**：时间标签 `[mm:ss.xx]` / `[mm:ss.xxx]`，一行多标签展开为多行；元数据标签（`[ti:]` / `[ar:]` / `[al:]` / `[by:]` / `[offset:]`）忽略；enhanced LRC 的 `<mm:ss.xx>` 词级时间戳忽略（只用于播放）；空行与纯装饰行（`---`、`***`）丢弃；编码 UTF-8 优先，失败尝试 UTF-8 with BOM / GB18030，替换字符 >1% 直接降为低置信；行级去重与长度护栏按 §8.1.1。

**译文与音译配对**：文件名后缀 `_trans` / `.trans.lrc` 且时间戳集合与原文一致 → 高置信译文；后缀匹配但时间戳只对齐 ≥80% → 中置信；行数一致但时间戳缺失 → 中置信（无时间轴）；无显式配对 → 不猜、不索引为译文；音译只认显式文件、不从拼音反推。**绝不机器翻译**、绝不把原文复制成"译文"凑层数。

**存储与版本**：`layer_confidence` 属文档内容 → 进 `rev`，变化必须重建该曲；解析规则变化 → 递增 `tokenizer_version`；健康页显示 `high / medium / low / none` 曲目数；回放对比按置信度分组，避免低置信层噪声掩盖真实回归。

---

## 6. 评测与验收基线

### 6.1 golden vectors（三层，逐层断言）

重写后要覆盖**结构**而不是"分析器输出字符串"，否则存储布局一变测试就得重抄：`vectors/plan/*.json` 断言 `{terms, minMatch, steps[{kind, field, fieldId, op}]}`；`vectors/rank/*.json` 断言 `{input: {query, candidates[{docId, kind, field, coverage, bm25}]}, expect: {order}}`（例如 exact 跨字段压过 prefix）。

必覆盖的向量族（条数下限）：归一化 40（NFKC / 重音 / 繁简 / 异体 / 全角 / 孤立代理 / 幂等）；切分 30（单字 / 两字 / 长 CJK / 假名 / 谚文 / 中英混排 / 数字 / 标点）；计划 40（每类查询形状 × **三种 scope** × 库画像）；桶序 30（10 个 kind 的偏序 + 跨字段 + 覆盖度 + 平局）；方案 20（`fast@1` / `default@1` / `recall@1` / `minimal@1` 各一份）；容错 20（`typo1` ≥4 字 / `typo2` ≥7 字 / 首字符不纠错 / CJK 不纠错）；负例 20。**唯一实现（C#）跑全部向量**，Dart 只消费结果。

### 6.2 负例集（"不该找到的"必须找不到）

每条断言**同时**检查结果集合（不得包含谁）与 `explain.kind`（不得来自哪一档）。

- N1 全库无「痛」查 `痛` → 空；N2 有「恨」无「爱」查 `爱` → 不返回「恨」；N3 仅有单字母标题 `A`/`I` 查 `爱` → 不返回；N4 整行歌词只有「啊」查 `爱` → 不因首字母整库命中；N5 两字查询无命中 `爱情` → 不返回只含「爱」或「情」的曲目；N6 纯英文库查单汉字 → 空（除非显式开启跨语言且有策展命中）。
- N7 多词部分命中 `夜 雨 恨` → 按 `minMatch` 返回、不整库放宽；N8 标题带 `Cover` 修饰查 `晴天` → 不把 `Cover` 当正向词；N9 文件名含 `2024` 查 `爱` → 不因文件名数字命中；N10 日文汉字标题（无假名）查中文拼音 → 不误判为中文读音（或按策略显式标注）；N11 仅译文含目标词查 `爱` → 可召回但必须 `field=lyricsTr` 且排在标题命中之后；N12 索引残留已删除曲目 → 结果侧过滤，不出现"幽灵曲目"。
- N13 查询含元字符 `a" OR b*` → 作为普通字符进入词元、不报错；N14 空 / 纯空白 → 空结果、零查询；N15 200 码点查询 → 截断 + 只跑字面步、不超时；N16 只有 emoji `🎵🎵` → 空结果；N17 单字母首字母输入 `z` → 不展开首字母支（只按字面 / 拉丁处理）；N18 高频词 `的` → 不因 prefix / phonetic 扫全库，可返回但受预算裁剪。
- N19 索引版本不符 → 降级 `LIKE`、不抛错；N20 构建进行中 → 读旧快照、结果完整；N21 `scope=lyrics` 但目标词只在标题 → 返回空（不得因降级成 `all` 而返回）；N22 3 字符拉丁词 `cat` + `recall@1` → **不**启用 `typo2`（词长 <7），不得命中 `cart` / `cut`；N23 7+ 字符 `beautiful` → 允许 2 错但首字符错仍不生成变体；N24 `scope=lyrics` + 单 CJK 字 `爱` → 空结果（不是"只查歌词"的整库命中）。

### 6.3 回放 harness 契约

输入一行一条（脱敏）：`{"q":"周杰伦 晴天","scope":"all","src":"desktop","ts":"…","count":128}`。输出每条查询一个对象：`before`（来自 S0/S1 固化的 baseline JSON，**不是**在同进程并行跑旧实现——旧代码已删除，基线是数据不是代码路径）、`after`、`changed[{id, from, to, why}]`、`metrics{overlap@10, ndcgDelta, msBefore, msAfter}`。

门限：**S1** `changed` 必须为空（等价）；**S2** `overlap@10 ≥ 0.7`、所有变化必须能归到 kind/field、`ndcgDelta ≥ -0.01`；**S3** `overlap@10 ≥ 0.8`、P50 改善 ≥30%、无负例回归。

### 6.4 qbench 集成与确定性

复用 `app/core/indexer/bench/qbench`，新增 `--replay` 模式（读上节 JSONL）；指标口径保持现状（P50/P95、P@k、R@k、MRR、NDCG、体积、构建耗时）；新增 §8.5 的 `footprint.json` / `startup.json` 并输出与 S0 基线的逐项比值。**CI 只编译不跑测试**，评测一律本地跑：日常 `PROFILE=quick`，正式基线需显式 `ALLOW_LONG_BENCH=1`，且不要连续满负载。

同一查询在同一 `(gen, scheme)` 下重复 10 次、跨进程、跨分页请求，top-k 必须完全一致——第 7 键（`doc_id`）就是为此存在。

### 6.6 测试矩阵（本地跑，不进 CI）

单元（`Normalize` 幂等、`rev` 确定性、元字符按字面处理、varint / CRC 往返、方案环检测）；属性 / 模糊（随机 Unicode 含非 BMP 与孤立代理、200 码点查询、全角 / 组合音标）；集成（构建 → 查询 → 增量 → 删除 → 全量重建；旧索引启动即删）；故障注入（构建中 `kill -9`、磁盘满、只读目录、损坏文件、两进程争锁、rename 被占用）；存储引擎（编解码往返、截断与翻转字节、三阶段 kill、O1–O10 flag 两两组合，flag 组合下 top-20 逐条一致）；跨平台（Windows / macOS / Linux；路径含空格 / 中文 / emoji；网络盘）；契约（JSON Schema；`highlight` UTF-16 偏移含 emoji）；资源（§8 三份 JSON 达 §8.0 比值）；内存口径（`rss_query` 必须报**匿名 RSS**：`/proc/self/smaps_rollup` 的 `Anonymous` 或 `GetProcessMemoryInfo` 的 `PrivateUsage`；file-backed mmap 另报 `rss_file`，不用包含 mmap 页的总 RSS 冒充"内存占用"）。指标口径要**相对化**：`df/N` 而不是绝对文档数。

### 6.7 回放 harness 的数据格式（S0 固化，S1/S2 复用）

**查询集**（`bench/.work/queries.jsonl`）：`{schema:1, id:"Q0001", query, scope, limit:20, total:"none", source:"fixed|replay|synthetic", weight:1, tags:[cjk/latin/mixed/lyrics/single-char/typo/empty/derived]}`；`id` 一旦进入基线**不可复用**；固定 14 条 + 回放 200 条两组分开报，回放集按 `(query, scope)` 去重并按频次加权抽样，日志不足时从 `library.db` 按 `sha256(track_id)` 派生补齐（标 `derived`）；丢弃空串、纯空白、长度 >200 的查询；**冻结后不许为了"结果好看"改查询**。**日志与脱敏**：桌面端 `query_log.dart` 只写本地 JSONL（`{ts, query, scope, resultCount, clickedTrack, gen}`），**不写入**文件路径、设备 id、用户名、IP、播放历史；查询文本属用户数据，只留在 `bench/.work/`（`.gitignore` 忽略），**绝不入库 / 上传**；导出必须是用户显式操作（默认关闭）；仓库只放合成样例与 schema。

**语料与基线**：真实库固定 5k 子集（按 `sha256(track_id)` 升序取前 5k），`corpus_hash = sha256(sorted(track_ids))`，hash 变化 → 必须重新基线；另加 400 首合成语料（含 CJK / 拉丁 / 假名 / 谚文 / emoji 标题）；语料元数据不入库。基线文件 `bench/.work/baseline-<commit>.json` = `{schema:1, commit, builtAt, corpus{kind, tracks, hash}, queries{count, hash}, options{scheme, lyricsPinyin, lyricsInitials}, index{fileBytes, liveBytes, buildMs, openMs}, results{Q0001: {ids, total, p50Ms}}}`，`ids` 只存**前 100**；基线只在本机，PR 里贴聚合指标与 diff 摘要、不贴用户查询；同一 `commit + corpus_hash + queries_hash + options` 必须复现同一份 `ids`。

**diff 报告与运行纪律**：`{id, query, oldTop, newTop, overlap@10, ndcg@10, emptyOld, emptyNew, p50Old, p50New, deltas[{rank, old, new, why}]}`；聚合指标 `overlap@10 = |A₁₀ ∩ B₁₀| / 10`、`NDCG@10`（有点击标签时用点击做相关度，无标签只报 overlap）、`emptyRate`（分 tag）、`P50 / P95`（只统计成功响应）。运行：`replay corpus --library … --tracks 5000 --out …`（同时写出 `<out>.corpus.json` 供 `--corpus-hash` 使用）、`replay run --index … --queries … --out run-<commit>.json --corpus-hash <hex>`。**禁止**用回放集反向调 scheme 参数（过拟合）；每次 S3 子任务都要给同一查询集的 before/after；报告必须写 commit、corpus_hash、queries_hash、options。

---

## 7. 风险、检测与未决

| # | 风险 | 触发信号 | 缓解 / 处置 |
|---|---|---|---|
| R1 | 桶序改变用户熟悉的排序 | 回放 `overlap@10` 下跌；空结果率上升；用户反馈"搜歌名却排在后面" | **不设排序回退开关**；上线前用回放 + 负例 + 人工抽检定档，上线后只向前修 |
| R2 | 歌词拼音默认开后读音步仍可能爆量 | `search.step.candidates{phonetic}` 超预算；P95 超标 | 词典 df 预算 + Cap + 块跳过；歌词首字母默认已关；**不许关拼音** |
| R3 / R4 | DocStore 原文与首字母 bigram 增大体积 / 倒排 | 体积增量 >10 MB / 50k；段体积对比（`era-index stats`） | 只存归一后的元数据（不存歌词）+ 列式字典化；首字母只对元数据段生成 |
| R5 | 段哨兵泄漏进结果或词表 | `era-index health` 检查 `zzsepzz` 计数 / 词条 | 启动时断言；词典扫描跳过；查询编译器禁止生成 |
| R6 | 构建中断导致长时间无索引 | 构建失败日志；搜索长期走 LIKE | 未提交段自动忽略；自动重试；索引可丢弃，不阻塞播放 |
| R8 / R9 | 策展双语表数据 / 许可证未就绪；增量 `rev` 在 scanner 侧未实现 | S4 启动前检查清单；`rev` 列缺失 | 未就绪则 S4 不启动（跨语言留在 T1 现状）；`rev` 缺失退回应用侧哈希（正确但慢），记 warn 不阻塞 |
| R10 | 方案 / 参数调优又变成补丁堆 | `search.plan.steps` 持续上升；PR 只改常量不附回放；scheme 版本越来越多 | 已发布 scheme 不可变；改行为必须升 `@version` 并附回放 diff + 负例 |
| R11 | 搜索逻辑又漏回 Dart | PR 里出现 `pinyin` / `highlight` / `snippet` 等算法代码 | 代码评审清单 + 一条"Dart 不得 import 索引器数据表"的静态检查 |
| R12 | 全量重建把机器打满 | 构建耗时 / CPU 长时间 100% | 构建限速（分批 + 让出）；遵循仓库"禁止长时间满负载基准"红线 |

**已定，不再重开**：`passes` 在 v2 删除，诊断只保留 `explain` + `trace`；`scheme` 变更只影响缓存键、不重建索引；首字母 bigram 与拼音用不同 `field_id`，必须有一条向量证明 `xz` 不会误命中拼音音节；歌词拼音是独立字段族（`0x21`），与元数据读音分开且**必须保留位置**（5k eval 已证明免位置会掉 P@1 / NDCG），只有可选音译层 `0x07` 生产默认免位置（短语降级为 AND，`explain` 标注）。

**仍未决（不阻塞）**：`recall@1` 是否作为正式 UI 入口暴露（"深度搜索"），还是只在诊断 / 高级设置里；同曲多版本（remaster / live）是否做 `dedupe-versions@1`（需要曲目时长等额外字段）；S4 策展双语表的许可证与词表来源（未就绪则 S4 不启动）。

---

## 8. 硬指标：相对占用更低、启动与运行更快

> 这一节是**验收门禁**，不是"优化愿望"。所有数字都是**相对现状**的比值，基线由 S0 在同一语料上测出（`PROFILE=quick` 用于日常，正式基线用 `ALLOW_LONG_BENCH=1` 分段跑）。

### 8.0 基线口径与总目标

| 指标 | 定义 | 现状（30k 基准语料） | 目标 |
|---|---|---|---|
| `bytes_per_track` | 全量重建后的索引文件字节 / 曲目数；同时报 `live_bytes` / `file_bytes` | ≈ 12.75 KB（382.5 MB） | **≤ 0.80×**（≈ ≤ 10.2 KB） |
| `open_ms` | `era_search_open` 返回耗时 | 未单独统计（含在首查里） | **≤ 0.5×**，且 ≤ 50 ms @50k |
| `first_query_ms` | open 之后第一条查询（冷缓存） | 含约 1.1 s 表懒加载 | **≤ 0.6×**，且 ≤ 100 ms @50k |
| `query_p50` | 常用查询池 P50 | 30.2 ms（拼音列开，LIMIT=10000） | **≤ 0.35×**（≈ ≤ 10 ms） |
| `query_p95` | 常用查询池 P95 | 69.7 ms | **≤ 0.5×**（≈ ≤ 35 ms） |
| `rss_peak_build` | 全量构建峰值 RSS | ≈ 181 MB @30k | **≤ 0.80×** |
| `rss_query` | 查询期**匿名 RSS**（堆 + JIT + 缓存；file-backed mmap 页单列 `rss_file`，不计入） | 未单独统计 | ≤ 60 MB |

> 附带约束：全量构建耗时不得比现状差 10% 以上（行 / 块去重的哈希成本应可忽略）；若明显变慢说明去重实现有问题，先修实现而不是放宽门禁。

> **2026-11-24 实测（30k，生产路径）**：`bytes_per_track` 0.60× / `open_ms` 3.94 ms / `first_query_ms` 1.39 ms / NativeAOT `rss_peak_build` 142 MB / `query_p50` 7.7–9.6 ms（0.26–0.32×）/ `query_p95` 28.5–32.3 ms（0.41–0.46×）/ `rss_query` 56.5–58.7 MB（5k / 30k / 48.7k）——**七项门禁 7/7 通过**（空闲机器；有并发负载时 p50/p95 会漂到目标边缘），S3 可进入合并评审。逐项数据与复现命令见 `docs/local-search-indexer-t314-gate.md`。

**能力基线（先于数字）**：体积 / 延迟门禁一律按 `lyrics_pinyin=on` 且**音节级召回完整**计算；"关掉歌词拼音"不是达标手段，也不作为默认值变更的借口。**三条不可谈判的约束**：① 体积只能**严格小于**现状（"持平"不算达标）；② 启动与首查不得因"多算法 / 多方案"变慢（`open` 阶段禁止全表扫描、全词表加载、全量哈希校验）；③ 延迟改善必须**逐条**成立，不允许用 pooled 摊平长尾。

### 8.1 体积削减手段（S3 必须落地，按收益排序）

> **功能不可用体积换**：`lyrics_pinyin` 是**一等能力**，不许删除、不许默认关闭来达标。V1 / V3 / V5 / V6 / V7 严格无损；V2 是"词仍在、相邻要求放宽"的精度取舍，且**2026-11-26 修正后只对可选音译层生效**（歌词拼音免位置已被 5k qbench eval 否决：ALL P@1 0.973→0.838）。

| # | 手段 | 预计节省 | 召回影响 | 备注 |
|---|---|---|---|---|
| V1 | **歌词行级去重**（归一后相同的行只索引一次） | 歌词 token 的 20–40% | 无（重复行不提供新词） | 副歌重复是主要来源；对原文 / 译文 / 拼音同时生效 |
| V2 | **仅可选歌词音译不存位置**（只 doc 级命中，只存 postings） | 音译层的位置块 | **精度取舍**：音译短语降级为 AND；无位置短语的 bm25 贡献为 0 | `PinyinLyrics` **禁止**免位置；元数据拼音 / 首字母仍存位置 |
| V3 | **歌词列不建 unigram**（只 bigram） | ≈ 2 token/行 | 无（单字查询本来就不查歌词） | 与 `RequireMetadataForSingleChar` 一致 |
| V4 | **`initials_lyrics` 默认关**（`pinyin_lyrics` 始终保留且默认开） | 歌词派生列的 15–25% | 歌词**首字母**默认不可用（拼音不受影响） | 首字母是独立能力，设置项可随时开启 |
| V5 | `lyrics_rom` 仅在存在显式音译层时写入 | 小 | 无 | 现状已部分如此 |
| V6 | **病态数据护栏**（默认 4096 唯一行 / 128 KB **每层**） | 仅挡异常数据 | 仅当真实分布超护栏时才截断尾部 | 按层独立计数；触发必记指标 |
| V7 | DocStore 只存元数据原文，不存歌词 | 避免 +15 MB | 无 | 歌词片段查询期从 `library.db` 读 |

**8.1.1 歌词长度：按层独立、去重后计数、只挡病态数据**

真实歌词原文 p95 常在 150 行以上，叙事曲 / vocaloid / 长版可达 400–600 行，带翻译时三层轻松破千——**按总行数 256 截断会误伤正常曲目**。规则：**按层独立**（原文 / 译文 / 音译各自计数，互不挤占）；**去重后计数**（先做 V1 再判护栏，副歌重复不计入）；**默认不截断**（正常歌词全量入索引，护栏只是异常数据熔断）；**护栏默认值** 4096 唯一行 / 128 KB 每层（远高于真实 p99.9）；**触发可见**（截断尾部 + `search.index.lyrics_truncated{layer}` 指标 + warn 日志，禁止静默）；**阈值可校准**（用真实库 p99.9 决定，若 >4096 则**上调护栏**而不是接受截断）；**译文独立**（没有译文层就不写，不用原文冒充）；**分层统计**（各层去重率分别统计，译文重复率通常低于原文）。

> 结论：体积不靠"砍歌词"，靠 V1 去重 + V3 去 unigram + V4 关首字母 + 存储编码；V2 只保留可选音译层；V6 只在异常数据时兜底；positions 压缩由 O8 块级位打包承担（5k −4.16%）。模型预期：v1 编码 **0.55–0.75×**；计入歌词拼音（默认开）后仍应 **≤0.75×**，门禁仍是 **≤0.80×**。若只到 0.80×，优先加 V1 的去重率与 O1–O7，**不要**先关歌词拼音。

> 反过来：**"拆表 / 换引擎"本身不省内容**（同一批 postings 换了个容器）。无损体积来自去重、编码与压缩；拆表 / 自研引擎买的是"主路径不扫读音列"的延迟与更紧凑的布局。

**若 V1–V7 仍不足 0.80×，只在"无损"范围内加杠杆**：L1 `lyrics_rom_tok` 仅在显式音译层写入（2–5%，现状本就如此）；L2 词典前编码 + 块索引调优（3–8%）；L3 倒排块压缩（PForDelta / 位打包，5–12%，位置 O8 + 倒排 O11/O12 已落地）；L4 元数据列式 + 字符串字典化（2–5%）；L5 更快 / 更频繁合并压低死行比例（2–5%，只影响写放大）。**明确拒绝**（会丢能力或明显降召回）：关闭 / 默认关闭歌词拼音；只对副歌或前 N 行建歌词拼音；把歌词拼音改成"整词合并"导致音节级召回消失；对歌词拼音设行数上限。若无损手段仍达不到 0.80×，**由用户决定**是否接受某一项精度取舍——实现方不得自行降级，也不得把"关功能"写进默认配置。

**落地进度（O11/O12，2026-11-27）**：5k 语料同一 `library.db`，基线 file 25,563,565 B / Postings 4,950,439 B；O11 only 时 file 25,523,261 B / Postings 4,910,135 B（Postings −0.81%）；O11+O12 时 file 25,441,844 B / Postings 4,828,719 B（−2.46%），Positions 不变（16,207,455 B）、5,088.4 B/曲，合计 **file −121,721 B（−0.476%）**。qbench eval 37 题新旧索引的 `queries[]` 与 `aggregate` **逐字段完全相等**（ALL P@1 0.9730 / P@10 0.9054 / NDCG@10 0.9778 不变）；新 reader 读旧索引 `verify` 通过，旧 reader 对新索引报"倒排块 flags 非法"；`index_format` 仍为 1（本地重建，不升版）。

### 8.2 启动预算（open 阶段只做常数级工作）

| 阶段 | 允许做的事 | 禁止做的事 | 目标 |
|---|---|---|---|
| 动态库加载 | OS 映射 + NativeAOT 静态初始化 | 读段、建索引对象 | 由 OS 决定 |
| `era_search_open` | mmap Header + CommitSlot + Manifest；校验 CRC；读段列表与能力；分配句柄 | 遍历词典、解码倒排、全量哈希、扫描 DocStore | **≤ 10 ms @50k** |
| 数据包校验 | 比对二进制内嵌的 `DATA_PACK_ID` 与 `Manifest.data_pack_id` | 对每个 `.tsv` 做全量哈希 | O(1) |
| 方案解析 | 内存注册表查询 + 能力交集 | 动态反射 / 动态加载程序集 | < 1 ms |
| 首查 | 按需映射需要访问的段（mmap 页按需缺页） | 启动时预读整库 / 预加载读音表 | ≤ 30 ms @50k |

关键设计：**数据包身份而不是全量校验**（`manifest.json` 的 sha256 构建期校验并写入索引，运行期只比对 `DATA_PACK_ID`，全量哈希放设置页显式动作）；**懒加载按能力**（纯中文库永不加载日文读音表，`typo` 只在 `recall@1` 且首次使用时才扫词典）；**`open` 只读一个 Manifest**（段列表、版本锚、能力、`gen` 都在里面，没有 schema 解析、没有连接池）。

### 8.3 运行预算（逐条，不用 pooled 掩盖）

| 阶段 | 目标 P50 | 上限 P95 | 说明 |
|---|---|---|---|
| 计划编译（≤10 次词典二分） | 0.1 ms | 0.5 ms | `df` 在词典条目里，不读倒排 |
| `literal-exact`（1–2 步） | 1–2 ms | 6 ms | 块跳过 + 顺序解码 |
| `literal-prefix` | 1–2 ms | 5 ms | 仅末词；词典区间扫描 |
| `phonetic-*`（仅必要时） | 2–4 ms | 12 ms | 独立字段族 + Cap |
| DocStore 复核（≤2k 候选） | 0.2 ms | 1 ms | 列式块读，一次取回 |
| 排序（≤5k 候选） | 0.1 ms | 0.5 ms | 桶序 + 固定大小堆，不排全命中集 |
| **常见查询合计** | **≤ 5 ms** | **≤ 20 ms** | 不含首次 open |

三条运行期禁令：**查询期不统计全库**（`df` 只从词典条目读，`total` 默认不计数）；**不对全命中集排序**（每步 Cap + 合并后总量上限，固定大小堆取 top-k）；**不加载全量词表**（纠错扫词典前缀区间，`rss_query` 与词表规模解耦）。只读配置：整个索引文件 mmap（32 位 / 地址空间不足时退化为块读 + 64 MB 块缓存）；结果 LRU（默认 128 条）与纠错候选缓存分开，键都含 `gen`；解码缓冲用 `ArrayPool<byte>`、迭代器是 `ref struct`；实际 mmap / 缓存值写入健康报告。

### 8.4 模糊搜索的紧凑实现（同时解决体积、启动、内存）

现状 `LoadFuzzyVocabulary` 把全量词表读进内存（50k 曲可达数百万条，启动慢、常驻内存大），与"相对占用更低"冲突；EraStore 不需要词表副本——**词典本身就是排好序的**：查询 `helo` → 对每个变体前缀（`he` / `hl` / `el` / `eo` / `lo`）各做一次 `lower_bound(field_id || prefix)`，扫 ≤2 个词典块（约 128 条）得候选，再跑有界 Damerau（长度差 ≤1、首字符替换不算），命中 ≤32 个变体；**不含歌词**（歌词拼写纠错是伪需求，去掉后体积与延迟都降一个量级），只收 **ASCII 词**（`^[a-z0-9]+$`，CJK 不做编辑距离纠错）；不需要 `vocab_meta` 表、不需要 `prefix2` 索引、启动零成本，单次查询 O(log V + 桶大小)。

### 8.5 验收方式与测量协议

`bench/qbench` 增加三类输出（同一语料、同一查询集）：`footprint.json`（`bytes_per_track` / 各段体积（词典 / 倒排 / 位置 / DocStore / Stats / Tombstones）/ 垃圾字节 / 各层与各字段族字节）、`startup.json`（`open_ms` / `first_query_ms` / 懒加载耗时，日文库与中文库各一组）、`latency.json`（逐条 P50/P95 + pooled，pooled 只作参考不作判据）。门禁：S3 合并前必须给出与 S0 基线的**逐项比值**，任一项未达 §8.0 即不合并；每次 S3 子任务（V1–V7）单独给出体积变化；不允许用 `PROFILE=full` 之外的样本外推。

测量协议：语料 = 30k 合成（`SEED=20261013`）+ 真实库固定 5k 子集，两组都要报；查询集 = 固定 14 条 + 回放集前 200 条，两组分开报；歌词分布 = 每层行数 p50/p95/p99/max + 去重率 + 护栏触发数（作为 V6 阈值依据）；冷启动 = **新进程第一次** `era_search_open` / 第一条查询，不在同进程内重复测；热查询 = warmup 5 次、采样 60 次；体积 = 总文件大小（提交后）+ 各段字节；机器 = 同一台、同一电源模式、无并发构建并记录 CPU / 介质；基线 = S0 的 `baseline-<commit>.json` 留在本地 `bench/.work/`；每项 3 轮取中位数，单轮异常（>20% 偏差）必须复测。任何"优化"如果只改善 pooled 而单条长尾没变好，判为**未达标**。

---

## 9. 配置项与设置页映射

| 配置键 | 默认 | 作用域 | 改它要重建吗 | 设置页位置 |
|---|---|---|---|---|
| `search.index.enabled` | 关 | 总开关 | 否 | 设置 → 搜索 → 本地曲库搜索索引 |
| `search.index.lrc` | 关 | 索引 `.lrc` 侧车 | 是（内容变） | 同上「索引 .lrc 侧车歌词」 |
| `search.index.pinyin` | **关** | 元数据拼音 / 首字母 / 读音列 | 是（写列变） | 同上「元数据拼音检索」 |
| `search.index.lyrics_pinyin` | **关** | 歌词拼音列 | 是（写列变） | 同上「歌词拼音检索」 |
| `search.index.initials_lyrics` | **关** | 歌词首字母列 | 是（写列变） | 同上「歌词首字母检索」 |
| `search.index.romaji_lyrics` | **关** | 歌词罗马音列 | 是（写列变） | 同上「生成歌词罗马音索引」 |
| `search.index.lyrics_guard_lines` | `4096` | 每层唯一行护栏（仅挡病态数据） | 否（下次构建生效） | 隐藏 |
| `search.index.lyrics_guard_bytes` | `131072` | 每层字节护栏 | 否（下次构建生效） | 隐藏 |
| `search.scheme` | `default@1` | 检索方案 | **否** | 隐藏（随版本） |
| `search.merge.interval_hours` | `24` | 合并最长间隔 | 否 | 隐藏 |
| `search.cache.capacity` | `128` | 结果缓存条数 | 否 | 隐藏 |

原则：**用户可见的设置项越少越好**。派生列开关全部**编译内置、默认关闭**，由设置页显式开启；关闭只写偏好、**不强制重建**，现有索引保留并在下次显式「重建索引」时收敛。实现口径：构建选项匹配只要求"索引能力 ⊇ 当前请求"，关闭不会触发全量，开启索引里没有的能力才触发。其余全部由 `scheme` 随版本走，避免用户调出"我自己也复现不了的搜索行为"。

以下**不是**配置项：`explain` / `snippet` / `total`（请求参数）；`degradeTo`（方案定义）；精确度 / 邻近度复核与单字只查元数据（方案策略）；候选预算（方案策略）；`mmap` / 块缓存大小（默认按库大小与可用内存自适应，仅诊断页显示实际值，内部 `options_json` 可覆盖但**不作为用户设置暴露**）。**设置迁移**：旧键（如 `enableLocalSearchIndex`）在升级时做一次性映射，映射不到的删除并记 info；不存在"读到旧键就按旧语义跑"的路径。

### 9.1 搜索 UI 状态机（构建 / 降级 / 分页 / 重启）

UI 只消费附录 D 的响应、不推断搜索语义，但必须把 `partial` / `restart` / `degraded` 表达清楚。状态：`idle`（查询为空：最近搜索 / 提示，不发请求）、`debouncing`（输入变化：保留旧结果，150ms 后发请求）、`loadingFirst`（骨架行，输入框仍可编辑）、`loadingMore`（滚到底 + `next` 非空：列表尾部 loading）、`results`（列表 + 计数）、`empty`（`items=[]` 且无错误："没有找到" + 清除筛选入口）、`degraded`（`scheme=fallback@1`：列表 + "基础搜索（索引未就绪）"标签）、`indexBuilding`（健康状态 `absent/building`：进度条 + 仍可用 `fallback`）、`partial`（结果保留 + 底部"结果可能不完整"）、`error`（错误码且 `fallback` 也失败：错误提示 + 重试按钮，不显示空列表冒充"无结果"）、`restarting`（清空列表按同一请求重查第一页）。

转换：输入变化 → `debouncing` →150ms→ `loadingFirst` →响应→ `results` / `empty` / `degraded` / `partial`；`results` 滚到底 → `loadingMore` → 追加；`restart=true` → `restarting` → `loadingFirst`（同一查询，`cursor=null`）；错误 2/3 → `indexBuilding` + `degraded`（触发 build）；构建完成回调 → 若查询非空则静默重跑第一页。

**硬规则**：① **单请求**（只保留一个 in-flight，新输入使旧响应作废，按请求序号丢弃而不是按耗时猜）；② **不改写查询**（不在 Dart 截断 / 去词 / 转拼音，查询原样送 C#）；③ **中途不追加**（`restart=true` 必须清空并重查）；④ **切换条件重置**（`scope` / `filter` / `total` 变化 → `cursor=null`、清列表、回顶部）；⑤ **翻页不变参**（`loadingMore` 复用第一页的 `scope/filter/total/scheme`）；⑥ **加载中可编辑**（不允许全屏 spinner 抢焦点）；⑦ **IME 保护**（组合期间不触发搜索）；⑧ **高亮防御**（`0 ≤ start ≤ end ≤ text.length`，越界忽略该段不抛异常）；⑨ **无障碍**（结果变化向 live region 播报"找到 N 条结果"，`partial` / `degraded` 也播报）；⑩ **日志**只记 `requestId / gen / scheme / partial / errorCode / ms`。

**与构建任务交互**：设置页开启后 UI 订阅进度 JSON，`indexBuilding` 期间搜索走 `fallback` 不阻塞播放；构建完成（`state=done`）比较 `gen`，变化则静默重跑当前查询第一页（滚动位置回顶部）；构建失败（`state=failed`）回到 `degraded`，显示一次 toast，不自动重试轰炸。**与 `total` 的展示**：`total=-1` → 不显示总数只显示当前条数；`totalExact=true` → "共 N 首"；`totalExact=false` → "10000+"；`clamped=true` → 底部"仅显示前 10000 条"。

---

## 10. 术语表

- **term**：查询经归一化 + 脚本切分后的一个检索单位（一个 CJK 段 / 一个拉丁词）；**kind**：该候选的最终匹配类型（exact / phrase / prefix / partial / pinyin / initials / reading / crossLingual / typo）；**field**：命中的字段族（title / artist / album / filename / lyrics / lyricsTr / lyricsRom）；**step**：计划里的一次存储查询（一个 kind × 一个字段族 × 一个迭代器）。
- **evidence**：候选的匹配证据（kind + field + matchedTerms + coverage），排序的唯一输入；**bucket**：排序键的层级，桶间字典序、桶内才允许 bm25；**df**：词的文档频率，EraStore 词典条目直接携带。
- **seg_sep**：段间哨兵 token，阻断跨段短语假命中；**rev**：曲目内容指纹（128 bit），增量的唯一判据；**gen**：索引世代号，**每次提交写事务 +1**（全量 / 增量 / 合并收尾都算），用于缓存与游标失效。
- **EraStore**：自研存储（单文件 + 不可变段 + 前编码词典 + 块压缩倒排 + 提交槽）；**段（segment）**：一次不可变写入单元，查询在段上并行 / 归并；**提交槽（commit slot）**：文件末尾 40 字节的双缓冲记录，指向当前 Manifest，是原子提交点。
- **tombstone**：逻辑删除标记，合并时把活 doc 搬到新段、旧字节成为垃圾；**前编码（front coding）**：排序词典的公共前缀压缩（存"共享前缀长度 + 后缀"）；**block_max**：倒排块内最大 tf / 最大分数，用于跳块与预算。

---

## 附录 A：旧机制 → 新机制映射

- `CompileMatch` 三支平铺 OR → 拆成 `literal-exact` / `literal-prefix` / `phonetic-exact` 三个 step；`MinExact` 短路 → `min_match` 曲线 + 计划期预算；六趟 + 丢词 + CJK 容错 → 计划里的 7 个 step（顺序保留、语义边界显式化）。
- `bm25` 单池排序 → 桶序 + 桶内 bm25（跨桶不可比）；`initials_meta_tok` 整段 token → 首字母 bigram（无 unigram，仍禁止单字母）；`pinyin_lyrics_tok` / `initials_lyrics_tok` → 独立字段族 `0x21` / `0x22`（拼音默认写、首字母默认关，均带位置）。
- `reading_meta_tok` + `reading_tok` 副本 → `field 0x17` + DocStore 原文；`indexed_mtime` → `rev`（内容指纹，根治 D-3）；`optimize` → 分层段合并（死行 ≥20% / 段数 ≥24，单次 2s）。
- `AnalyzerVersion` 单锚 → `index_format` / normalizer / tokenizer / scheme / data_pack 多锚；20+ 个布尔开关 → 算法注册表 + 命名 scheme；Dart 侧高亮 / 片段 / 脚本判定 → 全部下沉 .NET；Unihan 全量释义 → 策展表（最低桶，降低发散）。

## 附录 B：参数与默认值（初版，待 S1 回放校准）

| 参数 | 值 | 依据 |
|---|---|---|
| `min_match(n)` | `1→1, 2→2, n≥3→ceil(2n/3)` | Solr `mm` 分段 + 现有 M-3 结论 |
| 前缀条件 | 仅末 term；拉丁/拼音 ≥3；CJK 单字走 `字*` | 现状 + Meilisearch §3.5 |
| 容错词长 | ≥4→1 错；≥7→2 错；首字符替换**不生成变体**（等同算 2 错） | Typesense / ES / 审计 §21 |
| 读音步 | 单 CJK 字不生成；库画像无日/韩则跳过 | 审计 §13 |
| 跨语言步 | 单字禁止；仅策展候选；最低桶 | 审计 §14 + 本文 S4 |
| 候选预算 | literal 2k / drop 1k / phon 1k / reading 500 / cross 300 / typo 300 | 回放校准 |
| `maxQueryFrequency` | 拉丁/拼音词 `df/N > 1%` 不生成前缀/读音/容错；CJK bigram 一律不做容错 | Lucene 0.01；CJK bigram 的 df 分布更平，1% 几乎全禁，故按脚本分治 |
| 合并 | 死行 ≥20% 或段数 ≥24；单次时间预算 2s | §3.3.0.6；可中断 |
| 歌词去重 | 行级（归一后相等），目标去重率 ≥20% | §8.1 V1 |
| 歌词 unigram | 不建（只 bigram） | §8.1 V3 |
| 歌词护栏 | 4096 唯一行 / 128 KB **每层**（去重后计数；正常歌词不截断） | §8.1 V6；阈值由真实库 p99.9 校准 |
| 歌词读音 | 字段族 `0x21`，**保留位置**（默认关、设置页可开）；`0x22` 首字母默认关 | §8.1 V4 + ADR-4 + 5k 质量门 |
| 模糊词表 | 词典前缀区间 + 有界编辑距离（**无额外表**） | §8.4；禁止全量载入词表 |
| `total` 默认 | `none`（响应 `total=-1`） | §3.6 |
| `limit` 上限 | 10000（超出截断并返回 `clamped=true`） | UI 单屏用不到更多 |
| 查询预算 | 整体 50 ms；单步 deadline 150 ms | 超时置 `partial`，不 abort |
| 结果缓存 | LRU 128 条，键含 `gen` / `scheme` / 全部开关 | §3.8 |
| 只读映射 | 整文件 mmap；32 位 / 地址空间不足退化为块读 + 64MB 块缓存 | §8.3 |
| 写锁等待 | 5000 ms（读不需要锁） | §3.8 |
| EraStore 倒排块 | 128 doc/块，块内 Δvarint | §3.3.0.3 |
| EraStore 内存段 | 64 MB 或 16k doc 刷盘 | §3.3.0.6 |
| EraStore 合并 | 死行 ≥20% 或段数 ≥24；单次 2s | §3.3.0.6 |
| EraStore 词典块 | 每 64 条一个块索引 | §3.3.0.2 |
| EraStore 垃圾回收 | 垃圾 >30% 触发全量重建 | §3.3.0.6；单文件不原地删 |

## 附录 C：代码落点

C# 为唯一实现：`Analyzer.cs`（归一化 / 版本拆分）、`SearchScheme.cs` + `SchemeRegistry.cs`（方案注册表）、`SearchPlan.cs` / `SearchPlanCompiler.cs`（计划数据结构与编译）、`SearchSession.cs`（执行器）、`SearchRanker.cs`（桶序）、`SearchPolicy.cs` / `SearchStats.cs`、`EraStore/Format.cs`（varint / CRC32C / 块编解码）、`EraStore/SegmentWriter.cs` / `Manifest.cs`、`EraStore/SegmentReader.cs` / `PostingsCursor.cs` / `DocStore.cs`、`EraStore/Merger.cs` / `Verify.cs`、`EraStore/Iterators/`（Term / Prefix / And / Or / Phrase）、`EraStore/Expression.cs`（MATCH 子集语法）、`EraStore/Bm25.cs`、`SearchFallback.cs`（`era_search_fallback`）、`SearchHighlight.cs` / `SearchSnippet.cs`、`SearchPaging.cs`、`IndexerEngine.cs`（`rev`）、`IndexerJson.cs`（`explain` / `highlight` / `snippet`）、`Program.cs`（子命令）、`bench/qbench/QueryEval.cs.txt`（回放 / 评测）。Dart 只保留：`search_index.dart`（版本探针 + 请求组装）、`search_models.dart`（解析与渲染）、`indexer_ffi.dart`（FFI 绑定）、`library_store_pager.dart`（翻页展示）、设置页（索引状态）。

## 附录 D：`era_search_*` 内部契约 v2（可整体替换）

Dart 与 C# 是同一个安装包里的两层，没有第三方调用方；因此这里**只保证一份契约**，不做 `api:1` 兼容。所有结构用 `api` 字段标注版本，当前为 **2**。

> **落地范围**：已实现 D.1 的 `api_version` / `open` / `run` / `free` / `close` / `health` / `decorate`，以及 `era_search_fallback` 与构建入口 `era_index_run` / `era_index_cancel` / `era_analyze` / `era_set_log_sink`；`explain`（前 50 条）、`highlight`（前 300 条）、`snippet`（前 300 条）与 `cursor` / `next` / `restart`、`total=capped|exact` 均已落地。`era_index_start` / `wait` / `free` 任务句柄与 per-handle 缓存分片仍是设计形态（当前构建为同步 `era_index_run` + 全局 `era_index_cancel`）。错误码 4（Busy）是协议预留：查询期无写任务，通常不返回。

### D.1 ABI 与所有权

```c
int32_t era_search_api_version(void);                    // 返回 2

int32_t era_search_open(const char* index_dir, const char* options_json,
                        era_search** out);
int32_t era_search_run(era_search* h, const char* request_json,
                       char** out_json, int32_t* out_len);
void    era_search_free(char* json);                     // 成功 / 错误 JSON 都归它释放
void    era_search_close(era_search* h);

int32_t era_search_fallback(const char* library_path, const char* request_json,
                            char** out_json, int32_t* out_len);
int32_t era_search_health(const char* index_dir, char** out_json);

// 按页补高亮 / 片段（不重跑排名）
int32_t era_search_decorate(era_search* h, const char* request_json,
                            char** out_json, int32_t* out_len);

// 索引构建（与查询句柄分离；同一进程同一路径只允许一个写任务）
typedef void (*era_progress_fn)(const char* json, void* user);
int32_t era_index_start(const char* library_path, const char* index_path,
                        const char* options_json,
                        era_progress_fn on_progress, void* user,
                        era_index_task** out);
int32_t era_index_wait(era_index_task* t, int32_t timeout_ms);  // 0=完成 2=超时（任务继续）
int32_t era_index_cancel(era_index_task* t);                    // 幂等；已提交批次保留
void    era_index_free(era_index_task* t);
```

- 所有返回的 `char*`（`run` / `fallback` / `health` / `decorate`）都由 `era_search_free` 释放，**不能**混用 `free` / `CoTaskMemFree`；进度回调的 JSON 只在回调期间有效，需要保留就复制。
- `era_search_run` 可在**不同句柄**上并发；同一句柄内部串行（或由调用方保证不并发）。
- 回调在**工作线程**上触发；回调里禁止再调用任何 `era_*` 接口（避免自锁）。
- `out_json` 在失败时也返回**错误 JSON**（不是 NULL），方便调用方记日志。
- 句柄持有 mmap 与缓存；`close` 后所有迭代器 / 结果失效。

`era_index_start` 的 `options_json`：

```jsonc
{ "full": false,             // true = 全量；false = 增量（版本不符自动升全量）
  "index_lrc": false,        // 索引 .lrc 侧车
  "pinyin": false,           // 元数据拼音 / 首字母 / 读音（默认关）
  "lyrics_pinyin": false,    // 歌词拼音（默认关）
  "initialsLyrics": false,   // 歌词首字母（默认关；兼容 initials_lyrics）
  "romaji_lyrics": false,    // 歌词罗马音层（默认关）
  "merge_pages": 2000 }      // 有界合并页数
```

`era_search_open` 的 `options_json`：

```jsonc
{ "scheme": "default@1",     // 缺省用索引默认
  "cache_capacity": 128,     // 结果 LRU 条数（0 = 禁用）
  "mmap_bytes": 268435456,   // 0 = 关闭 mmap
  "log_level": "warn",       // debug | info | warn | error
  "libraryDb": "/…/library.db" }  // 可选：查询期过滤已删除曲目
```

未知字段忽略并记一条 warn（内部接口，不做严格 schema 拒绝）。

`era_search_fallback` 的响应与 `era_search_run` **同构**（`api: 2`），区别只有：`scheme` 固定为 `fallback@1`（表示"无索引，SQL 降级"）；不返回 `explain` / `trace`；`highlight` 仍返回原文区间；排序用简化的字段权重（title > artist > album），不做桶序。

### D.2 请求

```jsonc
{
  "api": 2,
  "query": "周杰伦 晴天",
  "scope": "all",              // all | metadata | lyrics
  "limit": 50,                 // 1..10000；0 或缺省 = 20
  "cursor": null,              // 不透明游标（上一次响应的 next）
  "total": "none",             // none | capped | exact
  "explain": false,            // 只对前 50 条返回 explain
  "highlight": true,           // 对前 50 条返回 UTF-16 区间
  "snippet": false,            // 只对前 10 条返回歌词片段
  "scheme": "default@1",       // 缺省用索引默认；未知值回退默认并在响应里标注
  "filter": null               // { "trackIds": ["<32 hex>", ...] }，≤50k
}
```

| 字段 | 类型 | 默认 | 校验 / 截断 |
|---|---|---|---|
| `api` | int | — | 必须 = 2；缺失 / 1 → 码 1 |
| `query` | string | — | 去首尾空白后 0..200 码点；空串直接返回空结果（不报错）；超长截断并置 `queryTruncated` |
| `scope` | enum | `all` | 非法值 → 码 1 |
| `limit` | int | 20 | `<1` → 20；`>10000` → 10000 + `clamped=true` |
| `cursor` | string | null | ≤4KB；非法 → 码 1 |
| `total` | enum | `none` | 非法值 → 码 1 |
| `explain` / `highlight` / `snippet` | bool | false | — |
| `scheme` | string | 索引默认 | 未知 → 用默认，响应 `schemeRequested` 保留原值 |
| `filter.trackIds` | string[] | null | ≤50k，元素必须 32 hex；超出 → 码 1 |

**拒绝的旧字段**：`minExact` / `candidateCap` / `fuzzy` / `ranking` / `engine` 出现即 **码 1**，`detail.reason = "deprecated_field"`——让"忘了删旧字段"的调用方立刻暴露，而不是静默按新语义跑。

`filter.trackIds` 语义：先按库范围召回候选再按 `trackId` 过滤；为保证填满 `limit`，召回上限按 `2×limit` 放宽；过滤集合是查询期 `HashSet`（≤50k，约 3MB），池化复用，不参与排序键；过滤后不足 `limit` 返回实际数量且不置 `partial`（用户显式过滤，不是超时）；列表内搜索优先用 `scope=metadata` + `filter`。

### D.3 响应

```jsonc
{
  "api": 2,
  "gen": 12,
  "scheme": "default@1",
  "schemeRequested": "default@1",
  "items": [
    {
      "trackId": "0123456789abcdef0123456789abcdef",
      "score": -12.3,                    // 仅诊断；顺序才是契约
      "explain": { "...": "见 D.3.1" },   // explain=true 且前 50 条
      "highlight": [                     // highlight=true 且前 50 条
        { "field": "title", "start": 0, "end": 2, "mode": "literal" }
      ],
      "highlightTruncated": false,
      "snippet": {                       // snippet=true 时才有
        "field": "lyrics",
        "text": "…",
        "ranges": [ { "start": 3, "end": 7 } ],
        "truncated": false
      }
    }
  ],
  "total": -1,               // total=none → -1；否则为计数
  "totalExact": false,       // total=exact 且未超时 → true
  "partial": false,          // 超时 / 预算裁剪
  "clamped": false,          // limit 被压到 10000
  "queryTruncated": false,   // query 超过 200 码点
  "restart": false,          // 游标失效，需从第一页重查
  "next": null,              // 无更多为 null
  "trace": null,             // explain=true 时为 D.3.3 对象
  "timings": { "planUs": 120, "execUs": 2400, "rankUs": 90 }
}
```

- `items` 顺序就是结果顺序；`score` 不参与客户端排序。
- `explain` / `highlight` 只对**前 50 条**生成（其余为 `null`）；`snippet` 只对前 10 条生成，文本 ≤512 UTF-16 code unit；`timings` 是诊断字段，允许缺失。

#### D.3.1 `explain`

```jsonc
{
  "version": 1,
  "kind": "exact",              // exact|phrase|prefix|partial|pinyinExact|pinyinPhrase|initials|reading|crossLingual|typo
  "field": "title",             // title|artist|album|filename|lyrics|lyricsTr|lyricsRom（排序实际使用的字段）
  "fieldId": "0x01",            // 排序字段 id（§3.3.1）
  "resolvedField": "title",     // 诊断：explain 期逐列探测的真实字段（不参与排序）
  "resolvedFieldId": "0x01",
  "matched": 2,                 // 命中的查询 term 数
  "total": 2,                   // 查询 term 总数
  "coverage": 1.0,              // matched / total（量化后）
  "exact": "equal",             // equal|startsWith|contains|none
  "proximity": 0,               // 0 = 相邻；无位置时 = -1
  "positioned": true,           // false = 该步无位置，短语降级为 AND
  "bucket": [0, 1, 0, 0, 0],    // 前五个排序键：kind / coverage / field / exact / proximity
  "bm25": -12.3,                // 第 6 键，仅桶内
  "lexicalSources": [           // 该候选被哪些 step 召回（诊断）
    { "step": "lexical", "kind": "exact", "field": "title", "matched": 2, "positioned": true }
  ]
}
```

- `bucket` 只放前五键，不放 `bm25` 与 `docId`，避免浮点与内部 id 进 UI 契约；`positioned=false` 表示该步没有位置信息（短语降级为 AND），不是错误。
- `kind` 的 wire 名是 10 档 lowerCamel（`pinyinExact` / `pinyinPhrase` 不合并成 `pinyin`，否则丢掉读音趟的精确 / 短语档）。
- `resolvedField` / `resolvedFieldId` 为诊断探针；`lexicalSources[].step` 早期是趟次名（如 `lexical` / `dropTokens`），计划步骤编号稳定后可改为整数下标。

#### D.3.2 高亮（`highlight=true`）

```jsonc
"highlight": [
  { "field": "title",  "start": 0, "end": 2, "mode": "literal" },
  { "field": "artist", "start": 0, "end": 5, "mode": "reading" }
]
```

- `start/end` 是 **UTF-16 code unit 偏移**，与 Dart `String` 索引一致；`end` 不含。
- `mode`：`literal`（原文）/ `reading`（拼音 / 罗马字）/ `initial`（首字母）。
- 每个字段最多 32 段、最多 4 个字段；超出置 `highlightTruncated=true`。
- 读音高亮由 C# 用同一分析器重算；归一化改变长度时退化为只高亮字面，不猜。
- 歌词高亮需要原文，只在 `snippet=true` 时返回；否则只给 `field` 级说明。

#### D.3.3 `trace`（`explain=true` 时返回）

```jsonc
{
  "steps": [
    { "i": 0, "kind": "exact", "fieldId": "0x01-0x04", "op": "term",
      "est": 12, "returned": 5, "state": "ran", "ms": 0.8 },
    { "i": 3, "kind": "prefix", "fieldId": "0x01-0x04", "op": "prefix",
      "est": 400, "returned": 0, "state": "skipped", "reason": "kind_dominated" }
  ],
  "skipped": [
    { "i": 5, "reason": "budget" },
    { "i": 6, "reason": "df_gate" },
    { "i": 7, "reason": "capability", "missing": "phonetic_lyrics_initials" }
  ],
  "truncated": [
    { "i": 2, "what": "prefix_expansions", "limit": 128 }
  ],
  "deadlineHit": false
}
```

`reason` 取值固定：`kind_dominated` / `budget` / `df_gate` / `capability`。`steps[].state` 取值：`ran` / `skipped` / `degraded`（无位置降级）。`truncated[].what` 取值：`prefix_expansions` / `df_estimates` / `typo_variants`。

### D.4 错误

```jsonc
{
  "api": 2,
  "error": {
    "code": 3,
    "message": "index version mismatch",
    "retryable": false,
    "detail": { "anchor": "tokenizer_version", "expected": 2, "actual": 1 }
  }
}
```

| 码 | 含义 | `retryable` | 调用方动作 |
|---|---|---|---|
| 1 | 请求 / JSON 无效 | false | 修请求；旧字段出现也走这里 |
| 2 | 索引不存在 / 未就绪 | true | 触发构建 / 用 `era_search_fallback` |
| 3 | 版本 / 能力不符 | false | 删除重建 |
| 4 | 忙（写任务 / 锁被占） | true | 稍后重试或等待 |
| 5 | IO / 磁盘满 / 只读 | false | 提示用户；保持 `LIKE` |
| 6 | 内存不足 | true | 降级 `LIKE`，记录 |
| 7 | 已取消 | false | 正常路径，不告警 |
| 8 | 内部错误（bug） | true | 记日志 + `LIKE` |

- 失败**不通过空 `items` 表达**：语法 / 版本问题必须是错误码。
- `detail` 只放可安全展示 / 记录的结构化信息，不放路径与用户数据。
- `era_search_fallback` 的响应与正式查询同构，`scheme` 固定 `fallback@1`，`explain` / `trace` 为空，`highlight` 仍返回原文区间。

### D.5 游标

`next` 是 **base64url(32B)**，客户端只回传、不解析：

| 偏移 | 大小 | 字段 |
|---|---|---|
| 0 | 1 | `version=1` |
| 1 | 8 | `gen` |
| 9 | 4 | `scheme_hash`（FNV-1a） |
| 13 | 1 | `kind_rank` |
| 14 | 2 | `coverage`（0..10000） |
| 16 | 1 | `field_rank` |
| 17 | 1 | `exact_rank` |
| 18 | 2 | `proximity` |
| 20 | 4 | `bm25`（IEEE-754 f32） |
| 24 | 8 | `doc_ref = (segment<<32) \| local` |

- 翻页时 `gen` 或 `scheme_hash` 与当前不符 → `items=[]`、`next=null`、`restart=true`。
- 游标非法 / 越界 → 码 1，不返回半页结果。
- `limit` 跨页不变；改变 `scope` / `filter` / `total` 必须从第一页重查（服务端检测到差异 → `restart=true`）。

### D.6 健康与进度

`era_search_health(index_dir, char** out_json)` 供设置页：

```jsonc
{
  "api": 2,
  "state": "ready",            // absent|ready|building|corrupt
  "gen": 12,
  "scheme": "default@1",
  "anchors": { "index_format": 2, "normalizer": 1, "tokenizer": 2,
               "scheme": 1, "data_pack_id": "…" },
  "capabilities": ["surface_text", "phonetic_meta", "phonetic_lyrics_pinyin", "…"],
  "docs": 48759,
  "segments": 4,
  "liveBytes": 242000000,
  "fileBytes": 268000000,
  "garbageBytes": 26000000,
  "deadRatio": 0.04,
  "pendingWrites": 12,
  "pendingDeletes": 3,
  "lastBuildMs": 95000,
  "lastMergeMs": 1800
}
```

`era_index_start` 的进度回调 JSON（每次 50 曲或阶段切换时一次）：

```jsonc
{
  "api": 2,
  "task": "build",             // build|refresh|compact
  "phase": "analyze",          // scan|analyze|write|merge|commit
  "state": "running",          // running|done|cancelled|failed
  "done": 1200, "total": 30000,
  "docsPerSec": 410, "etaMs": 70200,
  "changed": 1200, "deleted": 3, "errors": 0,
  "truncatedLyrics": 0, "gen": 12,
  "error": null                // state=failed 时为 D.4 的 error 对象
}
```

### D.7 演进与校验

1. **`api` 必须 = 2**；缺失或 1 → 码 1，直接降级 `LIKE`，没有旧路径。
2. **只增不改**：新增字段允许，删除 / 改语义必须升 `api`。
3. 客户端必须忽略未知字段；服务端对未知**顶层**字段记 warn 并忽略。
4. 每次改请求 / 响应结构，同步更新：本附录、Dart DTO、golden 请求 / 响应、JSON Schema。
5. 本地契约测试（`tests/contract/`）：每个示例过 Schema；`highlight` 的 UTF-16 偏移用 emoji 用例验。
6. 不改 CI：Schema 校验属编译级静态检查，可在 `dart analyze` / 本地测试跑，不新增工作流步骤。

### D.8 契约 golden 集（本地跑，不进 CI）

目录：`tests/contract/` 下 `cases.json`（id → request / expectations）、`request/C01.json …`、`response/C01.json …`、`schema/request.schema.json`、`schema/response.schema.json`、`README.md`。

规则：附录 D 的每个**字段**至少被一条用例覆盖；每个**错误码**（1–8）至少一条；`trace.reason` 每个枚举值至少一条；`explain.kind` 每个 kind 至少一条（主矩阵覆盖 exact / pinyin，其余放 `tests/contract/kinds/` 扩展集）；游标必须做"两页无重复 + `gen` 变化 → `restart`"两类断言；校验失败只报"哪条用例、哪个字段、期望 vs 实际"，不打印整份响应；运行 `dotnet test app/core/indexer/tests --filter Category=Contract`（本地，不进 CI）。

| id | 请求要点 | 必须断言 |
|---|---|---|
| C01 | 普通查询；`explain=false`、`highlight=true` | `api=2`；顺序稳定；`explain=null`；高亮区间合法 |
| C02 | 同上 + `explain=true` | `bucket` 长度 5；`trace.steps` 非空；`lexicalSources` 有来源 |
| C03 | `scope=lyrics`、拼音查询 | `field` 属于歌词族；`positioned=true`；不返回元数据命中 |
| C04 | 高频词 + `total=capped` | `total ≤ 10001`；`totalExact=false`；`partial=false` |
| C05 | 小语料 + `total=exact` | `totalExact=true`；`total` 与朴素实现一致 |
| C06 | `limit=20000` | `clamped=true`；`items ≤ 10000` |
| C07 | 250 码点查询 | `queryTruncated=true`；只跑字面步；不报错 |
| C08 | `limit=10` + 第二页 `cursor` | 两页无重复；`next` 可继续或为 null |
| C09 | `cursor` 后重建索引（`gen+1`） | `restart=true`、`items=[]`、`next=null` |
| C10 | `filter.trackIds` 子集 | 只返回子集；不足 `limit` 时 `partial=false` |
| C11 | `snippet=true` | 只有前 10 条有 `snippet`；`ranges` 在文本范围内 |
| C12 | `era_search_fallback` 同请求 | `scheme=fallback@1`；`explain/trace=null`；高亮仍有效 |
| C13 | `api=1` | 码 1；`detail.reason=api_mismatch` |
| C14 | 带 `minExact` | 码 1；`detail.reason=deprecated_field`、`field=minExact` |
| C15 | 索引不存在 | 码 2；`retryable=true` |
| C16 | 锚不符（`tokenizer_version`） | 码 3；`detail.anchor=tokenizer_version` |
| C17 | 写锁被占 | 码 4；`retryable=true` |
| C18 | 空串 / 全空白 | 成功；`items=[]`；`total` 按模式为 0 或 -1；不打开索引 |
| C19 | `晴天😀`（非 BMP） | 高亮 `start/end` 按 UTF-16；emoji 占 2 个偏移 |
| C20 | 未知 `scheme="x@9"` | 成功；`scheme=default@1`；`schemeRequested="x@9"` |
| C21 | 未知顶层字段 `"foo":1` | 成功；忽略并记 warn（不进响应） |
| C22 | 构建中 `cancel` | 进度 `state=cancelled`；`era_index_wait=7`；`gen` 不倒退 |
| C23 | 高频词 + 前缀 | `trace.skipped{reason=df_gate}`（或不生成该步） |
| C24 | 索引缺 `phonetic_lyrics_initials` + `recall@1` | `trace.skipped{reason=capability}`；`scheme` 降级可见 |

**C02 期望响应（节选）**：

```jsonc
{
  "api": 2, "gen": 12,
  "scheme": "default@1", "schemeRequested": "default@1",
  "items": [{
    "trackId": "0123456789abcdef0123456789abcdef",
    "score": -12.3,
    "explain": {
      "version": 1, "kind": "exact", "field": "title", "fieldId": "0x01",
      "matched": 2, "total": 2, "coverage": 1.0,
      "exact": "equal", "proximity": 0, "positioned": true,
      "bucket": [0, 1, 0, 0, 0], "bm25": -12.3,
      "lexicalSources": [
        { "step": 0, "kind": "exact", "field": "title", "matched": 2, "positioned": true }
      ]
    },
    "highlight": [{ "field": "title", "start": 0, "end": 2, "mode": "literal" }],
    "highlightTruncated": false,
    "snippet": null
  }],
  "total": -1, "totalExact": false, "partial": false,
  "clamped": false, "queryTruncated": false, "restart": false,
  "next": null,
  "trace": {
    "steps": [{ "i": 0, "kind": "exact", "fieldId": "0x01-0x04", "op": "term",
                "est": 12, "returned": 5, "state": "ran", "ms": 0.8 }],
    "skipped": [], "truncated": [], "deadlineHit": false
  },
  "timings": { "planUs": 120, "execUs": 2400, "rankUs": 90 }
}
```

**C13 错误响应**：

```jsonc
{ "api": 2,
  "error": { "code": 1, "message": "api mismatch", "retryable": false,
             "detail": { "reason": "api_mismatch", "expected": 2, "actual": 1 } } }
```

**C19 非 BMP 偏移**：`title = "晴天😀"`；UTF-16 为 晴(0) 天(1) 😀(2,3)；查询 `"晴天"` 命中区间 `{start:0, end:2}`；查询 `"😀"` 命中区间 `{start:2, end:4}`。偏移错误是这类契约里最常见的"看起来对、切片错一位"，必须用非 BMP 用例钉死。

## 附录 E：与成熟引擎的"借 / 不借"边界

| 参照 | 借（规则 / 参数） | 不借（代码 / 服务） |
|---|---|---|
| Meilisearch | `ranking_rules` 的分桶思想、前缀只给末词 | `milli` 的 Rust 实现、内嵌服务 |
| Typesense | `min_len_1typo=4 / 2typo=7`、`drop_tokens_threshold`、`_text_match` 位域 | GPL 代码、C++ 索引结构 |
| Lucene | `maxQueryFrequency` 思路、`minQueryLength`、`prefix_length` | Lucene 全家桶 |
| Navidrome | `(token OR token*)` 双形态、退化查询判定、声明式列权重 | Go 实现（可作对照测试） |
| Solr | `mm` 分段条件（`3<90%`） | 整个 Solr |
| Groonga | `match_escalation` 的分级思想 | LGPL 代码 |
| `fts5-cjk` | unigram 取舍、`cjk_query` 的"按命中数切分" | C 扩展（需 build 与逐连接注册） |

> 许可证提示：Typesense / Navidrome 是 GPL-3.0，Groonga 是 LGPL-2.1。我们只借"参数与规则"、独立实现；若要移植代码片段，先走 `docs/licensing.md` 的评审流程。

## 附录 F：决策记录（ADR）

| ID | 决策 | 状态 | 替代方案（为何不选） |
|---|---|---|---|
| ADR-1 | **存储引擎自研：EraStore**；SQLite 只用于只读 `library.db` | **已定** | FTS5：体积 / 启动下限被页与 b-tree 锁死；现成搜索引擎：格式与排序不受控 |
| ADR-2 | 排序用分桶字典序，不用加权求和 | 已定 | 加法权重存在"弱信号 × 高 TF"退化路径 |
| ADR-3 | 字面索引与读音索引物理分离 | 已定 | 同表加列：主路径被迫扫读音列，6.5–9.7× 延迟 |
| ADR-4 | 歌词**拼音是一等能力**（永不删除、编译内置）；**首字母**是独立可选能力。**2026-11-27 产品决策：派生列全部默认关，设置页可开，关闭不强制重建** | 已定（默认值已修订） | 关拼音换体积：违反"功能不可用体积换"；首字母默认开：噪声大、收益小 |
| ADR-5 | `rev` 由 scanner / 写库方生成 | 待落地 | indexer 自己算：要读全库大列，增量退化 |
| ADR-6 | 算法按角色注册、由 scheme 组合，不互斥分支 | 已定 | 布尔开关 + 条件编译：2ⁿ 组合无法测试与评审 |
| ADR-6b | 搜索逻辑全部下沉 .NET，Dart 不再实现同类算法 | 已定 | 两层各写一份：口径漂移、无跨层契约测试 |
| ADR-7 | 版本拆多维（format / normalizer / tokenizer / scheme / data_pack） | 已定 | 单 `AnalyzerVersion`：改阈值也全量重建 |
| ADR-7b | 能力协商 + `degradeTo` 方案 | 已定 | 运行期试错：列不存在才发现，用户看到异常 |
| ADR-8 | 首字母改 bigram（不出 unigram） | ✅ 已实施 | 整段 token：部分首字母（`xz`）永远搜不到 |
| ADR-9 | 段间插入 `seg_sep` 哨兵（实施为 `#` 边界 token） | ✅ 已实施 | 不插：跨段短语有极小概率假命中，难排查 |
| ADR-10 | 分页只用 keyset（不保留 offset） | ✅ 已实施 | 纯 offset：重建 / 增量后翻页漂移 |
| ADR-11 | 体积只接受**可控优化**：去重、编码、压缩、合并；仅可选歌词音译层生产默认为无位置，**歌词拼音必须带位置** | 已定 | 关拼音 / 只索引副歌 / 词级合并：丢能力或明显降召回；免位置歌词拼音已被实测否决 |
| ADR-12 | 模糊词表直接扫词典前缀区间（**无额外表**） | 已定 | 复制一份词表：启动慢、常驻内存大 |
| ADR-13 | **发布只带一个后端**（EraStore），无运行时切换、无双写、无引擎配置项 | **已定** | 双后端：两套故障模型、两倍测试面，违反"不回退" |

## 附录 G：数据、许可证与隐私

| 资产 | 来源 | 许可证 | 落点 |
|---|---|---|---|
| `nfkc.tsv` | Unicode 兼容分解（NFKD 语义，由生成脚本产出） | Unicode License | `data/` + manifest |
| `accent_fold.tsv` | NFD 派生 | Unicode License | 同上 |
| `variant_fold.tsv` | Unihan `kSimplifiedVariant` / `kJapaneseOldVariant` | Unicode License | 同上 |
| `kana_romaji.tsv` / `ja_readings.tsv` | Unihan `kJapanese*` | Unicode License | 同上 |
| 韩国罗马字 | 规则实现（`Korean.cs`，无数据表） | 自建 | 代码 |
| 拼音 | `ToolGood.Words`（版本固定 3.1.0.3） | Apache-2.0 | 依赖，不复制表 |
| 策展双语表（S4） | `data/lexicon_cross.tsv`（16 组双向，自建 seed） | CC0-1.0，需单独评审 | 未就绪不启动 S4 |
| 查询日志（回放） | 用户查询 | **隐私数据** | 只本地保存；导出必脱敏；不随仓库分发 |

隐私红线：查询日志**不得**进仓库、不得上传；回放 harness 只接受本地文件路径；`explain` 默认关闭，避免把命中字段写进长期日志。自带数据表（pinyin / simp_trad / gb18030 / en_blocklist）与英文阻断表已随 `ToolGood.Words` 引入而删除，仅保留 `nfkc.tsv`（ToolGood 不折叠 `ﬁ` / `①` 等兼容字）、`accent_fold.tsv`（NFKC 不折叠 `é` 等重音字母）与 `variant_fold.tsv`（ToolGood 词库缺口的日文新字体），三张表均由纯 .NET 的 `tools/gen_tables` 生成、无 Python 运行时依赖。

## 附录 H：开工前检查清单（S1 之前）

- `SearchSpec v1` 评审通过（本文 §3 升格为正式规格，含所有数字的证据链接）——已成文 `docs/search-spec-v1.md`，待人工评审；开关命名冻结为 `scheme` / `explain`（**不存在** `engine` / `ranking` / `index.schema` 回退开关）。
- 回放语料就位（桌面端查询日志导出为 JSONL：脱敏、去重、去空）——`replay sample` 已落地，真实日志只留本地、不入库；基准语料就位（400 合成 / 3k quick / 50k 真实子集三档可重复构建）——生成器与 `replay corpus` 已就位，50k 真实子集无数据。
- `qbench` 能在当前实现上跑出基线（延迟 / 召回 / 体积 / 启动四份 JSON）——quick 已跑，正式 30k / full 档与 50k 真实子集未跑；golden vectors 目录与加载器就位（C# 全量跑、Dart 只做响应 schema 校验）——analyze / query / plan / rank / scheme 已接线。
- 负例集 N1–N24 全部写成可执行断言——对照基线已落地（N15 / N19 / N20 已转 PASS；N10 / N11 / N18 曾 blocked，原因收窄到"缺 per-track 语言画像 / 单字歌词召回语义 / 计划期 df 预算"）；`rev` 的 canonical 格式冻结（C# 实现 + 向量，格式变更走 `rev2`）——**仍未冻结**；清理演练（搜索代码里搜不到旧符号 / 旧索引格式 / 旧 ranker）——FFI 层旧符号与旧请求字段已零残留，旧索引格式与旧 ranker 已随 T3.13b 删除。

## 附录 I：算法候选矩阵（可插拔清单）

**同一个角色可以有多份实现，方案挑一份或几份**；加算法不等于改核心，只等于加一行注册 + 一组向量。

- **Tokenizer**：现有 `bigram@1`（CJK bigram + 首尾 unigram）；候选 `trigram@1`（<3 字符无效，仅对照）、`unigram@1`（噪声大）、`wordseg@1`（ToolGood 词级）、`kana-bigram@1`——新分词必须给出体积 / 延迟 / 召回三项对比。
- **ReadingProvider**：现有 `pinyin-toolgood@1` / `ja-unihan@1` / `ko-romaja@1` / `romaji-canonical@1`；候选 `pinyin-multi@1`（多音字全展开）、`ja-kana-only@1`——只在索引侧生成，查询侧不新增转换。
- **Matcher**：现有 `exact@1` / `phrase@1` / `prefix@1` / `pinyin-joined@1` / `pinyin-phrase@1` / `initials-bigram@1` / `reading-bigram@1` / `cross-lingual@1` / `typo-damerau1@1` / `typo-damerau2@1` / `drop-term@1`；候选 `abbrev@1`（英文缩写）、`numeric@1`（年份 / 音轨号）、`pinyin-fuzzy@1`（模糊音）——每个 matcher 必须自带负例与预算估计，`typo2` 仅出现在 `recall@1`。
- **Ranker**：现有 `bucket@1`（唯一）；候选 `bm25-only@1`（对照）、`diversity@1`（同曲多版本去重）、`personalized@1`（需用户数据，暂不做）——任何 ranker 都只能有一个入口、不得后处理重排。
- **PostProcessor**：`highlight-literal@1` / `highlight-reading@1` / `snippet@1` / `dedupe-versions@1`（候选 `highlight-cross-lingual@1`）——纯展示，不参与排序。
- **IndexStore / Scheme**：`era-store@1`（唯一实现，不做第二后端、不做运行时切换）；方案 `fast@1` / `default@1` / `recall@1` / `minimal@1`（候选 `strict@1` 精确优先、`lyrics@1` 只搜歌词）——新方案必须声明 requires / degradeTo / 预算，不提供 legacy 方案。

新增实现的准入清单：声明 `Id` 与 `Capabilities`；给出至少一组 golden vectors（含负例）；给出 P50/P95 与对索引体积的影响（索引侧实现）；指定它进入哪个 scheme（或作为 `disabledByDefault` 候选）；不得修改任何已发布 scheme 的向量。

---

## 一句话总结

> 现有实现的问题不是"某个匹配规则不对"，而是**把召回、匹配语义、排序三件事塞进了同一个 FTS5 `MATCH` 字符串和同一个 bm25 池**，于是每修一个症状就得加一个全局常量、抬一次版本、重建一次索引。重写的正确姿势是：**索引只做候选召回，匹配类型变成显式证据，排序变成显式分桶；算法按角色注册，由可命名的方案（scheme）组合**，新增算法不改核心、降级方案只换名字；同时**把搜索逻辑全部收进 .NET**，Dart 只留 UI 与 IO；存储层换成自研 **EraStore**，不再让 FTS5 的页开销与 `detail` / `contentless` 语义决定产品能力。用"版本拆维 + 行为等价重构 + 只向前修"三条纪律保证不退回旧实现；每步都有负例、有回放、有删除清单——这样它才是"重写"，而不是第 24 批补丁。
