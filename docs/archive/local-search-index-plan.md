# 本地曲库搜索索引：歌词模糊搜索设计（Local Library Search Index）

> **⚠ 历史设计稿（v7 / FTS5 时代）**：本文描述的 `search.db` / `search_fts` / `schema_version=7` 已在 S3 被 **EraStore** 取代，v7 写入器已于 T3.13b 整体删除；现行实现、门禁与实测见 `docs/local-search-indexer-rewrite-plan.md` 与 `docs/local-search-indexer-t314-gate.md`（现行规格为 `docs/search-spec-v1.md`）。本文只保留当年的设计与验收基线作沿革。
>
> 状态：~~已实施（P0–P5 落地）~~ 设计稿 2026-10-13（v7 时代）。范围：为本地曲库增加索引能力，支持**歌词 / 元数据的模糊搜索**（中文优先），重点是**拼音搜索**与**多语言歌词层（原文 / 译文 / 音译）搜索**；`.lrc` 侧车歌词**可选索引（子开关，默认关闭）**。
> **总开关**：索引器整体**默认关闭**，由用户在设置中**手动开启**后才会加载模块 / 建库 / 查询（关闭时行为与现状一致，见 §2.4）。
> 关联：[local-library.md](local-library.md)（扫描与刮削）、[lyrics-amll-alignment.md](lyrics-amll-alignment.md)（歌词表现层）、[architecture.md](architecture.md)、[licensing.md](licensing.md)；召回精度与误召回边界见 [local-search-recall-precision-audit.md](local-search-recall-precision-audit.md)。
> 参考实现：KDE **Baloo + KFileMetaData**、Groonga `TokenBigram`、Lucene `CJKBigramFilter`、Xapian `CJK_NGRAM`、SQLite FTS5 `trigram`。实现语言：**C#（NativeAOT）**，与 `scanner` 同栈（§9.1）。

---

## 0. TL;DR

- **目标**：本地 `tracks` + 歌词可"模糊搜"——中文子串、**拼音 / 首字母**、**译文 / 音译层**、繁简互通、英文前缀 / 子串、字段加权、BM25 排序；`.lrc` 侧车可选纳入（子开关，默认关闭）。
- **默认关闭**：整套能力受**总开关**（设置项 `启用本地曲库搜索索引`，**默认关**）门控；未开启时**不加载 indexer 模块、不建 `search.db`、不接管搜索**，搜索回退现有 `LIKE`（§2.4）。
- **核心判断**：这类搜索取决于 **分析器 + 查询语义 + 排序**，**与存储引擎无关**——先做对分析器，存储先用现成的 FTS5（可替换）。**算力归属**：拼音 / 繁简 / 译文生成是**建索引时的一次性（增量）成本**，**不在查询路径上**；影响查询的是**索引体积**（列过滤 + 分级权重 + 增量缓存，§4.5）。
- **架构**：`scanner`（既有，写 `library.db`，源真值）→ **`indexer`（新，独立组件，读 `library.db`、写 `search.db`）** → Dart 查询；indexer 仅在总开关开启时按模块注册表按需加载。**查询侧同样是原生模块**：表达式编译 / 多趟兜底 / `bm25` 排序 / `docId → trackId` 映射全在 C#（一次 FFI 调用返回），Dart 只组装请求 JSON，不再用 `package:sqlite3` 执行 `MATCH`（只留 schema 探针）。
- **非目标**：在线曲库 / 在线歌词；**离线机器翻译**（只索引已有译文）；设备级 wear leveling。**后续演进**：FTS5 存储与 `indexer_*` ABI 已被 **EraStore + `era_search_*`** 整体取代（§5 / §9.2 为历史形态）。

---

## 1. 背景

### 1.1 现状

本地曲库 = SQLite `library.db` 的 `tracks` 表（`app/core/scanner/SqliteDirectWriter.cs`），C# NativeAOT `scanner` 直写、Dart 用 `sqlite3` FFI 读（`app/lib/services/scanner/tracks_db.dart`）。现有"搜索"是 `title LIKE '%q%' OR artists LIKE '%q%' OR album LIKE '%q%'`（`tracks_db.dart:134`）——前导通配符**用不上索引**、**完全不覆盖歌词**、无排序语义。歌词：内嵌标签写入 `tracks.lyrics`（`kfilemetadata` `Property::Lyrics` → `taglibextractor`），列表查询**懒加载**不携带；已有多层模型 `LyricMatchResult{content, translation, romaji}`（`lib/apis/lyric/types.dart`）与 `LyricLine{translation, romaji}`（`lib/services/lyrics/lyric_line.dart`）。**`.lrc` 侧车文件当前不被读取**（`local_lyric_source.dart` 只取内嵌标签 + `library.db`），本设计**首次引入**对 `.lrc` 的读取（可选、默认关闭，§4.4）。

### 1.2 参考实现（Baloo + KFileMetaData）为什么"几乎无法使用"

**分词**（`baloo/src/engine/termgenerator.cpp`）仅 `QTextBoundaryFinder(Word)`（UAX#29 词边界），**无 CJK 切分、无 n-gram**，一整段连续中文（到标点）被当作一个词元；**查询**（`searchstore.cpp` `constructContainsQuery`）"Contains" 实为**前缀匹配**或精确短语，**没有子串、没有编辑距离**；**正则**（`postingdb.cpp` `regexpIter`）未接入正常查询路径；**排序**（`sortResults`）按 `mtime` 倒序，**无 BM25 / TF-IDF**。结论：中文歌词除"整段开头"外任何子串都搜不到（"我爱你中国"是单个词元，搜"中国"不命中），命中顺序按文件时间——**失败在分析器 / 查询 / 排序三件套，不在存储层**，而它的存储（前向编码、delta+varint、前缀游标）反而是可借鉴的原料。另：歌词**确实被索引**了（`Property::Lyrics` 的 `shouldBeIndexed = true`），这不是覆盖率 bug。

### 1.3 目标 / 非目标

**目标**：① 中文**子串 / 词**搜索（"爱你" → 命中"我好爱你啊"）；② **拼音搜索**（全拼 `woaini` / 首字母 `wan` / 混合 `woai`）；③ **多语言歌词层**（原文 / 译文 / 音译都可检索）；④ **繁简互通**；⑤ 英文前缀 / 子串；⑥ **字段加权**（标题 > 歌手 > 专辑 > 歌词）与 **BM25 排序**；⑦ **`.lrc` 侧车**纳入索引（**子开关，默认关闭**，§4.4）；⑧ 分页、搜索范围可选、结果高亮（可选）。
**非目标**：在线源 / 在线歌词搜索；**离线机器翻译**（只索引文件 / 标签 / `.lrc` 中**已有**的译文）；跨库联邦搜索；设备级磨损均衡；把索引做成"可变事务型主库"。

---

## 2. 需求与验收

### 2.1 功能需求

查询字段 `title | artists | album | lyrics（原文） | lyrics_tr（译文） | lyrics_rom（音译） | filename`（可组合）；匹配模式：子串、前缀、短语、**拼音（全拼 / 首字母 / 混合）**、**译文 / 音译层**、繁简。**总开关** `启用本地曲库搜索索引`（**默认关**），关闭时整套能力不生效（§2.4）；**`.lrc` 侧车**受子设置项 `索引 .lrc 侧车歌词`（默认 **关**）控制，仅总开关开启时可用。输出：按 BM25 相关度（+ 少量 recency 兜底）排序的 `track id` 列表，可翻页；交互：输入去抖 250 ms（沿用 `library_store_core.dart`），空查询 = 原列表。

### 2.2 非功能需求（预算，已按实测校准）

| 指标 | 目标 / 实测 |
|---|---|
| 首次全量构建（25k 曲、含歌词 + 拼音 + 译文 + `.lrc`；总开关开启后） | ≤ 2–5 min（后台，与解析解耦） |
| 增量更新（变更 K 首） | ≈ K 成正比、秒级；实测「只改 1 首」**1.4 s**（阈值合并后，改前 ≈5.6 s） |
| 查询延迟 P50 / P95 | ≤ **20 ms / ≤ 80 ms**；实测 pooled **4.6 / 32.5 ms**（30k 大词表、LIMIT=10000） |
| 索引体积 | **上限 330 MB**；30k 实测 382.5 MiB、外推 25k ≈ 319 MiB（超原估 6%，复核后接受） |
| 峰值内存 | ≤ 数百 MB，可限（批大小自适应）；全量构建峰值 RSS 184 MB |
| 平台 | Linux / macOS / Windows，**进程内 FFI、无提权、无子进程**（遵守 AGENTS.md） |

> **体积校准**：索引是磁盘上按需读取的派生数据（不常驻内存）；体积大头是拼音列（含拼音档比无拼音档多 139 MiB），砍它等于牺牲拼音召回。判据见 `app/core/indexer/bench/REPORT.md` §6。
>
> **增量耗时构成**：主导项曾是收尾的 FTS5 `optimize`（全段合并，402MB 索引 4.5–13 s 且与脏曲数无关，而真实写路径 13.5 ms/20 首），另有约 **1.1 s 进程级一次性开销**（Unihan / 读音表 `Lazy<>` 首次加载）。合并**不能删**（跳过会让 `contentless_delete` 墓碑累积、宽命中退化：`爱你` 20 曲 +34% / 60 曲 +73% / 120 曲 +103%，排序不变），故改为**按累计改写曲数触发**（`IndexerOptions.MergeEveryUpdates`，默认 **30**）：常态增量只写不合并——改 1 首 5.6 → **1.4 s**，K=20 6.4 → **1.4 s**，K=200（跨阈值）17.8 → 20.9 s（批量本就跨阈值，收益集中在小改动）。**分界**：脏曲的*筛选与应用*始终**同步、完整**（阶段一探测 + 阶段二写入，不依赖后台任务）；合并只是物理整理，不改内容、失败也无损。

### 2.3 验收基线

用一组标注查询对比 analyzer 的召回@k / MRR，**先用数据定分析器参数**，再谈存储。已落地 `qbench eval`（`app/core/indexer/bench/qbench/QueryEval.cs.txt`，与 qbench 同项目同源编译），直接复用生产 `SearchSession` 测真实查询路径；金标准取**「曲库文本字面包含目标字串」**（不依赖被测分析器，避免循环论证），拼音 / 繁体查询由评测集给出目标字串（`woaini` → `我爱你`、`愛` → `愛`/`爱`）；窄 / 中档查询从曲库自动派生（同名曲目 2–10 首、15–200 首），换 `--tracks` / `--vocab` / seed 后不失效。

合成语料（30000 曲 / 大词表）基线：窄（≤10 首，3 条）P@1 1.000 / P@10 0.433 / R@10 1.000 / R@50 1.000 / MRR@10 1.000 / NDCG@10 1.000；中（11–500 首，2 条）1.000 / 1.000 / 0.667 / 1.000 / 1.000 / 1.000；宽（>500 首，11 条）0.909 / 0.936 / 0.003 / 0.013 / 0.955 / 0.931。判读：窄查询 R@50 = 1.000（该找到的都找到，P@10 低只因相关项只有 4–5 首）；宽查询 P@10 0.936 / NDCG@10 0.931（排序未退化）；唯一弱项是**单音节拼音 / 首字母**（`wo` P@10 0.800、`wan` P@10 0.500 / NDCG@10 0.452），成因是意图本身多解（`wan` 既是「我爱你」首字母也是「万 / 晚 / 完」前缀），**不是排序缺陷**。真实曲库可用 `qbench eval --library … --index … --spec <queries.json>`（格式见 `QueryEval.LoadSpec`）提供人工标注集。

### 2.4 总开关与默认行为（**默认关闭，用户手动开启**）

设置项 `启用本地曲库搜索索引`，**默认关**（`false`）。

- **关闭时（默认态，等价现状）**：**不加载** indexer 原生模块（不 `acquire`，符合按需加载语义）；**不构建 / 不更新** `search.db`、**不调度**增量；搜索**回退**现有 `title/artists/album LIKE '%q%'`（结果与排序同现状）；不读 `.lrc` 侧车。
- **开启时**：经模块注册表按需加载 → 首次**全量构建** `search.db`（后台），完成后增量维护；搜索切到 FTS5 `MATCH + bm25()`（表达式与排序在 C# 内，Dart 经 `indexer_query` 取回）；`.lrc` 子开关此时才生效。**切换语义**：关 → 开：`search.db` 不存在则全量构建，已存在则按世代增量收敛（不阻塞 UI）；开 → 关：立即停止调度与查询接管、回退 `LIKE`、**取消在途构建**（透传 `indexer_cancel`，在途关键段 await 后因总开关已关而不重开连接），`search.db` 作为**派生数据**默认**保留**（避免每次开关都全量重建），设置页另提供「重建索引 / 删除索引」；**应用启动时**若总开关已开则后台触发一次预构建（`SearchService.warmUpOnStartup`，不阻塞首帧、失败静默降级、幂等），关闭时**不触碰**模块 / `search.db`。
- **失败降级**：模块加载 / 构建失败**不阻断**搜索——自动回退 `LIKE` 并在设置页提示。这是**用户可见、可回退**的能力：默认零成本、零磁盘占用（首次开启后的构建时间与索引体积见 §2.2）。

---

## 3. 总体架构

```text
scanner(C#/AOT) ──写(源真值)──▶ library.db(SQLite) ──读+分析/世代增量──▶ indexer(C#/AOT 新)
      │ 遍历目录时解析 .lrc 写库（共享 shared/lyrics）                        │ 顺序写
      └──────────────────────────────────────────────────────────────▶ search.db(FTS5；世代化)
                                                                              ▲ 查询(MATCH + bm25)
                                        Dart UI（薄 FFI 客户端）──indexer_query──┘ 结果 JSON
```

要点：① **scanner 与 indexer 分离**（扫描在用户等待路径上，索引构建离线 / 空闲调度）；**`.lrc` 侧车由 scanner 解析入库**（§4.4），于是索引器**零文件系统访问**、侧车与曲目按 `tracks.id` 强绑定（旧实现逐曲枚举目录，成本 `O(曲目数 × 目录条目数)`）。② **索引不是源真值**：`library.db` 是唯一真值，`search.db` 可随时删除重建（落后是可接受的短暂状态）。③ **查询侧零 SQL**：Dart 只把参数编成请求 JSON，查询编译 / 六段渐进兜底 / `bm25` 排序 / `docId → trackId` 映射都在原生侧；Dart 只保留 `search_meta.schema_version` 探针（避免查询语义两处漂移）。④ **生命周期**：indexer 为独立 NativeAOT 模块，与 scanner 同级，仅在总开关开启时按需 `acquire`、**常驻不卸载**（NativeAOT 后台线程无法安全 `dlclose`，见 `docs/module-on-demand-load-plan.md`）。⑤ **默认关闭**：关闭时整条链路不参与，直接走 `library.db` 的 `LIKE`。

### 3.1 模块边界与契约（**indexer 不并入 scanner**）

**indexer 不做什么**：不遍历媒体目录、不发现 `.lrc`、不解码歌词——那是 scanner 的活；indexer 是纯 `library.db → search.db` 变换器（除自身产物外**零文件系统访问**）。**为什么保持两个 NativeAOT 产物**：① **可选性**（总开关默认关 → 不加载、不建库；scanner 是必需模块，合并会把"默认零成本"退化成"总是常驻"）；② **生命周期不同**（扫描可进度 / 取消，30k 约 0.3–0.6 s；索引构建后台空闲、可取消、可删除重建）；③ **派生数据可丢弃**（`IndexStore` 抽象正是落点）；④ **单写者**（各占一个库，WAL 无写锁竞争）；⑤ **查询侧仍需它**（高亮拼音走 `indexer_analyze`，展示侧分析必须与索引期分词同源）。**契约**：scanner 写 `library.db`（元数据 + 内嵌歌词 + `.lrc` 侧车列），indexer 只读 `library.db`、独占写 `search.db`、**不碰音乐目录**；曲库层在**扫描完成后**调 `SearchService.reindex()` 收敛（仅 `indexReady` 时触发，关闭态零成本）——否则索引就绪态查询不再回退 `LIKE`，扫描新增曲目会漏；共享代码只有 `shared/lyrics/LrcReader.cs`（两个 csproj 显式 `Compile Include`）。

---

## 4. 分析器（本项目的核心）

分析器对**索引**与**查询**必须**同构**。总链：`归一化 → 脚本切分 → 分词（CJK bigram / 拉丁整词） → 派生层（拼音 / 译文 / 音译 / 繁简） → 词元流`。

### 4.1 归一化与分词

**归一化**（顺序固定，两侧同源）：逐字符 NFKC 兼容折叠（离线表 `data/nfkc.tsv`，`InvariantGlobalization` 下 `String.Normalize` 不可用）→ **去音符号折叠**（`data/accent_fold.tsv`）→ **异体字补齐**（`data/variant_fold.tsv`，Unihan `kSimplifiedVariant`；日文新字体经旧字体串联，只补 ToolGood 繁简词库缺口：`鉄→铁`、`絵→绘`）→ 小写 → 繁转简（`ToolGood.Words` 词级）→ 标点 / 空白作分隔丢弃。

**脚本分类**（`shared/text/ScriptRanges.cs`，scanner / indexer 共用一份）：

| 脚本 | 分词 | 拼音 / 首字母列 |
|---|---|---|
| 汉字（统一表意 + 扩展 A + 兼容表意） | `bigram + 首尾 unigram`（v13；中间字走前缀 `字*`） | ✅（ToolGood 读音 / 首字母） |
| 假名（平 / 片 / 半角 / 音标扩展） | `bigram + 首尾 unigram`（v13） | ❌（无拼音读音，镜像只是噪声与体积） |
| 谚文（音节 / 字母 / 兼容字母） | `bigram + 首尾 unigram`（v13） | ❌ |
| 拉丁 / 数字 | 整词（末词 ≥3 字符可前缀） | ✅（整词原样镜像） |

> **实测修订**：旧实现只有汉字需要子串索引，假名 / 谚文落进"拉丁"分支 → **整段一个 token**，子串必然落空（真实库 82/165 首含假名，`くらりん` ⊂ `きゅうくらりん` 命中 **0**），且假名被镜像进拼音列（占歌词 9.6%，等于存三份）。归入子串脚本后假名子串命中 1，也不再被误判为"音译"层；`AnalyzerVersion` 5 → **6**（旧库全量重建）。

### 4.2 拼音搜索（重点之一）

对**任意含 CJK 的层**生成拼音写入独立列：**全拼** `我爱你` → 音节 `wo` / `ai` / `ni`（音节间空格，独立 token）；**首字母** → `wan`（整串单 token）；**混合**：查询侧把 `woaini` / `woai` / `wan` 归一成"音节目元"与"首字母元"两种形态再匹配。索引与查询一致：全拼查询串切分音节 → **单音节用 `prefix`**（`wo` → `"wo"*`，支持边打边搜）、**≥2 音节用相邻短语**（`"wo ai ni"`）；查询侧对**连写拉丁**按有效音节切分（完整覆盖才切、否则保留整词如 `hello`）。**英文过度切分门控**：最长优先结果须满足"音节数 ≥2 且每个音节长度 ≥2"，否则整体拒绝（`banana` 不切成 `ban an a`、`adele` 不切成 `a de le`）；已知残留 `panda` → `pan da`（短同形词与 `mama`/`women` 无法区分，不拦截），长度 ≥6 的英文词（`aiding`/`shanghai`）不再有阻断表保护。**前缀长度门控**：拼音 / 拉丁 / 数字词元**长度 <3 不加 `*`**——1–2 字符前缀（`"a"*`/`"wo"*`/`"ni"*`）在 30k 语料上命中 30000/30000、单条 59 ms，而这类输入几乎没有识别力。**首字母**用**独立列** `initials_tok`（v3 起），查询侧经 `{initials_tok} : "wan"*` **列过滤**、≥2 字符前缀（v2 同列导致首字母查询命中拼音音节）。**多音字**默认取主读音，高频多音字可索引**受控的多个候选**（膨胀见 §8）。数据来源与许可见 §9.4。

> **实测修订：拼音 ≥2 音节从「任意位置 `AND`」改为「相邻短语」**。FTS5 的 `ORDER BY bm25` 必须给**全部命中**打分，任意位置 `AND` 让常见拼音查询命中几乎整库（`woaini` 命中 29763/30000、单条 **131 ms**）；改相邻短语后命中 4592、单条 **18 ms**，精度更高（用户连写输入本就是连续拼音）。多音节分支不再对末音节加 `*`（`PinyinSegmenter` 只产完整音节，短语前缀形态更慢 54 vs 18 ms 且召回无增）。

### 4.2.1 日文读音映射（假名 → 罗马字 + 汉字音训读）

驱动：真实曲库以日文为主（52/165 标题含假名），假名原先进"拉丁"分支整段一个 token，罗马字检索（`kurarin` ⊂ `きゅうくらりん`）**命中 0**，而日文用户最自然的键入就是罗马字。

- **数据**（同一 Unihan 来源 / 同一 Unicode License / 同一定稿生成脚本）：`data/ja_readings.tsv` 由 `tools/gen_tables`（纯 .NET）从 Unihan **`kJapanese`**（假名；不用 `kJapaneseOn/Kun`——那是大写罗马字，口径会漂移）生成；`data/kana_romaji.tsv` 为自研表（Hepburn 主拼 + 常见 Kunrei 变体；促音重复后辅音、长音延长前元音、长元音用重复元音不用 macron）。
- **产出列** `reading_meta_tok`：**只索引元数据**（标题 / 歌手 / 专辑 / 文件名），值是罗马字的**字母 bigram**（与 CJK bigram 同构，查询侧用相邻短语即等价子串检索）。**歌词读音默认不索引**（整段读音 bigram 会把索引推高约 2×：真实 165 首 2.42MB → 4.53MB；去掉后仅 +3%）。**可选增强（默认关）**：设置「生成歌词罗马音索引」开启后，对**无 LRC 音译层**且含假名的歌词把 `lyrics.Readings` 写入 `lyrics_rom_tok`，LRC 音译整词**不覆盖**；开关记在 `search_meta.romaji_lyrics`，切换触发全量重建。
- **只在"看起来是日文"时产出**：任一源含假名 → 整首标记为日文（真实库歌手名常是纯汉字如 米津玄師，需借书目标题的假名标记），纯中文曲库**零产出、零体积、零跨语言噪声**。
- **查询侧**（`compileReading`，兜底趟——排在拼音宽松之后、跨语言之前）：拉丁 / 数字词元拆成字母 bigram **短语**（`"ku ur ra ar ri in"`）；用短语而非 `AND`（读数列是整段连续罗马字，`AND` 会把命中集放大到近乎整库——实测任取 3–6 个常见 bigram 都命中 83–85/165；乱串 `zorozoro` 命中 0）。**趟内分档**（schema v6）：命中候选回读 `search_docs.reading_tok`（读音 bigram 副本），按「整词前缀 > 整词包含」重排、档内仍按 bm25，只对 ≤ limit 候选做一次 `IN` 查询。
- **实测（真实 165 首日文曲库）**：`kurarin` → 1、`kyuukurarin` → 1、`yorushika` → 2（ヨルシカ）、`yone` → 2（歌手 米津玄師）、`kome` → 2（米 训读）、乱串 → 0。**已知限制**：Unihan 单字读音**不含跨字连读**（nanori），故 `yonezu` 不命中，单字可用（`yone`/`kome`/`tsu`/`shin`）；补齐需 nanori 词表（如 JMnedict，**CC-BY-SA**——与仓库现有 Unicode License 数据表不同，须由维护者决定是否引入）。

### 4.3 多语言歌词层：原文 / 译文 / 音译（重点之二）

**层来源**：① 内嵌标签 `tracks.lyrics`；② `.lrc` 侧车（§4.4）；③ 歌词管线解析后的原文 / 译文 / 音译行。层模型已存在（`LyricMatchResult.content / translation / romaji`、`LyricLine.translation / romaji`），indexer 直接消费。**每层独立列**：`lyrics_tok`（原文）/ `lyrics_tr_tok`（译文）/ `lyrics_rom_tok`（音译），使搜译文、搜音译都能命中，且可对原文层加权更高、避免译文喧宾夺主；按内容语言选分析器（中文层 bigram + 拼音，英文层拉丁整词 + 前缀）。**实现（已落地）**：从内嵌 `tracks.lyrics` 与 `.lrc` 按**相同时间戳多行**启发式拆分三层（含假名 / 谚文的行优先当原文——译文排在前面时中文不会被当原文；其余首个非拉丁行译文、纯拉丁行按位置判译文 / 音译；另有显式 `<name>.trans.lrc` / `<name>.romaji.lrc`），分别写入三列；纯文本整体归原文，无译文 / 音译则对应列空；原文层**不回退**；`AnalyzerVersion` 4 → 5 触发全量重建。**不现场翻译**：只索引**已有**译文。**跨语言检索**已**部分实现**：查询侧用 Unihan 释义扩展把英文词 → 候选汉字、汉字 → 英文词，作为**独立兜底趟**（`SearchQuery.CompileCrossLingual`，只在主趟 / 拼音宽松 / 读音趟均不足时才付；早期并入主趟作第 4 条 `OR` 分支，因高频候选把命中集放大到近乎整库而移出）；仅查询侧，不改索引内容、不递增 `AnalyzerVersion`；**向量检索 / MT** 不在本期。

### 4.4 `.lrc` 侧车歌词（**由 scanner 入库**；子开关默认关闭）

- **归属**：侧车由**扫描器**遍历目录时解析，写入 `library.db` 的 `lyrics_lrc` / `lyrics_lrc_trans` / `lyrics_lrc_romaji`（**原始文本**，保时间轴）+ `lrc_mtime` / `lrc_size` / `lrc_checked`（脏集锚点 + 存量库补齐标记）；解码与三层拆分**两个模块共用同一源文件**（`app/core/shared/lyrics/LrcReader.cs`）。
- **编码**：BOM（UTF-8 / UTF-16 LE、BE）→ 无 BOM 时严格 UTF-8 试解码 → **GB18030**（覆盖 GBK 及 4 字节序列，走 `CodePagesEncodingProvider`）→ UTF-8 替换兜底（不崩溃）。GB18030 属 NativeAOT**裁剪下最容易被悄悄弄坏**的一段，故备有**出厂形态回归用例**：`app/test/scanner_direct_test.dart` 跑在 AOT 产物上，四组**硬编码字节**（GBK 双字节 / GB18030 四字节 `U+20000` / UTF-16LE+BOM / 严格 UTF-8）；**改解码路径或升 .NET 后必须重跑**。
- **约定**：与音频同目录、同名 `.lrc`（大小写不敏感）；显式分层侧车 `<name>.trans.lrc` / `<name>.romaji.lrc`；目录清单**每目录建一次**（scanner 侧），探测 O(1)。**索引器零文件系统访问**：只从 `library.db` 读上述列，旧库缺列时降级为「无侧车」。**播放侧同时受益**：`TracksDb.lyricsById/ByPath/ByIds` 在内嵌歌词为空时回退 `lyrics_lrc`（此前出现「搜索得到、播放没词」）。
- **子设置项** `索引 .lrc 侧车歌词`（**默认关**）：控制**是否把该层纳入索引**；关闭时不索引、行为同现状（存储仍在库里供播放侧使用）。**增量**：`lrc_mtime/size` 纳入脏集；媒体未变而侧车变化时扫描器只 `UPDATE` 侧车列（不重解析标签）。
- **探测成本（实测 30k 曲 / 15k 侧车 / 单目录最坏布局，AOT 产物）**：稳态增量整轮 **0.27–0.28 s**（侧车部分 ≲0.1 s）——①目录清单每目录只枚举一次（本轮信任目录 mtime → 每曲 0 次目录 stat）②只有**真有侧车**的曲目才 stat。同名 `.lrc` 内容改写仍逐个 stat（mtime/size），故"改了侧车"立即可见；扫描中途新增 / 删除的侧车与媒体同语义（下一轮发现）。**升级**：旧库 `lrc_checked` 为空 → **下一轮扫描**自动补齐（只读 `.lrc`、不重解析标签；30k 曲 +15k 侧车 **0.46 s**），日志打印「侧车首次探测=N」；补齐之前索引器按「无侧车」降级并给可操作 WARN（`library.db 无 .lrc 侧车列 … 请先运行一次媒体扫描`）。
- **旧实现教训（已修）**：在索引器里逐曲探测侧车，成本 `O(曲目数 × 目录条目数)`——单目录 30k 曲实测全量 +lrc **393 s**、零脏曲增量 **161 s**。

### 4.5 算力归属与"为什么不拖慢搜索"

**生成（重）在索引时**：拼音 / 繁简 / 逐层分析对全库文本跑一次（增量只跑脏文档），C# 多线程 + 批处理，不阻塞 UI / 扫描。**查询（轻）在查询时**：只分析用户输入的那几个字，与库大小无关。**真正影响查询速度的是索引体积**，对策：① **列过滤**（`MATCH '{lyrics_tok} : ...'`）；② **分级权重**（`bm25()` 权重集中）；③ **可选物理分离**（最重的歌词索引放单独表 / 文件）；④ **缓存**（每曲分析结果持久化在 `search_docs`，重索引只重算脏曲）；⑤ **结果 LRU**（`SearchSession.CacheCapacity = 128`，键含查询串 + scope + limit / offset / fuzzy / minExact / candidateCap + `AnalyzerVersion`；单条 > 500 条不入缓存；会话随 `indexer_query_close` 丢弃）；⑥ **铁律：绝不把拼音 / 翻译放在查询路径上做**。

**宽命中查询的上界**：`ORDER BY bm25` 必须给**全部命中**打分，常见词元把单条延迟推到 O(命中集)，30k 最坏 **131 ms**。

⚠ **候选集上限机制已撤销（修正一个静默失效的生产 bug）**：原实现"先用无排序子查询按 rowid 取有界候选，再只给这批候选排序"（`WHERE rowid IN (SELECT … LIMIT 5000) ORDER BY bm25(...)`）是**错的**——`bm25()` 只在**含 `MATCH` 的查询块内**求值，外层 `IN (子查询)` 时每行分数恒为 `0`，`ORDER BY score` 退化为 rowid 顺序，**相关性排序整体失效且不报错**（默认 `candidateCap = 5000` 即所有查询都受影响；`晴`/`hello`/`爱你`/`love` 的 top200 全部零分，与理想 top200 只重合 2–32 条），而且**并不更快**。现实现 `WHERE search_fts MATCH ? ORDER BY bm25(...) LIMIT ? OFFSET ?` 一次全排序；`candidateCap` 参数保留以兼容旧调用方但**不再裁剪候选**；回归用例 `SearchLayerTests.RankingIntegrity`。代价是宽命中延迟上升（LIMIT=50 pooled P50 15.8 → 34.9 ms）——**把正确性买回来**的必要成本。

**元数据 / 歌词分列**：拼音与首字母各分两列（`pinyin_meta_tok` / `pinyin_lyrics_tok`、`initials_meta_tok` / `initials_lyrics_tok`），于是 `scope=metadata` 的列过滤**真正**只扫元数据（旧版混列时拼音查询收不住）。

### 4.6 参考实现对照与本期容错

对照结论：Baloo（整段一词元、前缀匹配、按 mtime 排序，无子串 / 无容错 / 无拼音）、Groonga `TokenBigram`、Lucene `CJKBigramFilter`、Xapian `CJK_NGRAM`、FTS5 `trigram`、Meilisearch 都能做 CJK 子串与 BM25 排序，但**拼音 / 繁简 / 译文层所有通用引擎都不提供**，必须自己预处理——这正是"自研分析器"的价值。

**容错实现**（查询层已整体下沉 C# 索引器：`SearchQuery*.cs` 编译表达式、`SearchSession*.cs` 做多趟调度 / bm25 / `docId → trackId`）：不引入索引侧词典 / 触发器，在**查询编译**侧做**分级（渐进多趟）**，逐趟递进、命中足够即短路：

1. **主趟** `CompileMatch`：三条支 `OR`（词法 / 拼音 / 首字母；跨语言支**不并入**）+ 相邻短语拼音 + **独立首字母列** + **前缀长度门控**。**v13 门控**：单字查询只搜可见文本列（`title/artist/album/filename`，拉丁单字额外含 `initials_meta`），不扫歌词 / 派生转写列；CJK 单字不生成读音支；多字 CJK 若有"无拼音读音的字"则整支跳过拼音 / 首字母；首字母支整体长度 <2 不生成；末词前缀同时保留精确词 `("tok" OR "tok"*)`。**1.5 丢词降级** `CompileDropTokens`（多词主趟不足时）：先试"少匹配一个词"（仍是字面匹配），CJK 按"歌名在尾部"先丢首位词，再用 `title_tok` / `artist_tok` 命中数（`FtsStore.CountMatches`）判断字段亲和度，越像歌手的词越早丢。
2. **拼音宽松兜底** `CompilePinyinLoose`（主趟 0 命中时）：音节**位置无关 `AND`**——纯 CJK 的**漏字（音节子集）/ 换位**靠这趟召回（`周伦` → `周杰伦`、`爱我` → `我爱你`）；每个有效拼音音节生成模糊音变体（声母 `zh/z、ch/c、sh/s、n/l、f/h`，韵母 `ang/an、eng/en、ing/in`，双向，原形 + 声母 + 韵母 + 组合，每音节 ≤4），同音节内 `OR`、音节间 `AND`，变体总预算 16（从**尾部音节**分配）。**2.5 日文读音兜底** `CompileReading`（v5）：拉丁词元的字母 bigram 短语 `AND` 到 `reading_meta_tok lyrics_rom_tok`（音译歌词列仅在开启「歌词罗马音生成」时含读音 bigram）。**3. 跨语言兜底** `CompileCrossLingual`（仍 0 命中时）：T1 候选 `OR`；查询只含一个汉字时丢掉「汉字 → 英文释义」方向（单字释义极度发散）。
3. **模糊趟**（含拉丁 / 数字词元时）`CompileFuzzy`：展开为**编辑距离 ≤ 1 的变体 OR 组**（删除 / 相邻换位 / **受限字母表替换**，不含插入；原词保留），词长 <3 不扩展，首字符不生成替换变体（首错等价于 2 错），单次变体数受 `maxVariants`（默认 500）约束、超限只扩展末个拉丁词元；拼音支天然覆盖**同音错字**。**词典化**：变体只在索引真实存在的词表内枚举——`FtsStore.LoadFuzzyVocabulary()` 用 `fts5vocab(main, search_fts, 'col')` 懒加载 `DISTINCT term`（只留 a-z/0-9，约万级、数百 KB 内存），按写入纪元缓存；`FuzzyVocabulary.PrefixRange` 二分取前缀区间，≤32 时用 `MyersWithinOne`（位并行 Levenshtein ≤1）+ 相邻换位精筛，过大退回前缀匹配；词表无候选时**退回无词表枚举**（回归用例 `SearchLayerTests.FuzzyVocabularyRecall`）；词表**不落盘、不改 schema、不递增 AnalyzerVersion**，加载失败退回旧行为。3000 曲实测词表仅 3755 条，模糊查询延迟下降约 3–5%。
4. **CJK 变体趟**（仍不足且查询含 CJK）`CjkVariants`：取 CJK 子序列生成**编辑距离 ≤ 1 变体**（**删除任一字符 / 相邻换位**，预算 ≤ 200），每个变体经**同一分析器**分析 → `CompileMatch`，合并为**单条** OR `MATCH`；子序列 <3 字不生成，混入拉丁 / 数字时跳过。各趟结果合并去重、**前面的趟次优先**。**替换型非同音错字（周杰伦→周杰轮）仍需相似字表，不在本期。**

**跨语言查询扩展**：独立兜底趟——Unihan 释义扩展（`data/def_en2hanzi.tsv` / `data/def_hanzi2en.tsv`，`EmbeddedResource` 内嵌）把拉丁 / 数字词映射为候选汉字、CJK 字映射为英文释义词，逐候选 `quoteToken` 以 `OR` 组合（总预算 ≤ 32、去重、剔除与查询拼音音节同形的噪声候选）。仅改查询侧。**改为渐进兜底的原因**：候选多为高频英文词（`愛` → `love`），`OR` 进主表达式会把命中集放大到近乎整库（30k 单条 116 ms → 移出后 20 ms 级）。**参数固化（3000 曲确定性语料）**：单英文词候选 ≤ 8（`EN2HANZI_MAX`），总预算 32 在单词查询永不触及（候选数 min 0 / med 8 / max 9），仅 ≥4 个英文词才截断；同时修正 `kDefinition` 解析（旧正则会把 `13th` 切出噪音词 `th`，覆盖 10.7% 文档），候选 `心` / `星` 由 10 降至 9。

**结果高亮**（后已下沉 C#）：字面匹配之外，用查询词元（`pinyin` / `initials`）在**展示文本的 CJK 段**内做连续 / 前缀匹配（`woaini` / `wan` 命中「我爱你」越段高亮）；按 `(text, query)` 记忆化、只对可视行调用，关闭态零成本。

---

## 5. 存储层（`IndexStore`，可替换）

### 5.1 接口

`open(path, mode)`（`build` | `read`）、`schemaVersion()`（不匹配 → 重建）、`put(docId, fields: DocTokens)`、`delete(docId)`、`commit()`（落盘 / 换世代）、`search(tokens, fields, limit, offset) -> List<(docId, score)>`、`optimize()`（离线 merge，非热路径）。

### 5.2 实现 A（当年推荐）：SQLite FTS5

库文件 `search.db`（与 `library.db` 分离，便于独立重建 / 分介质放置）；**预分词**后写入内容列，交给 `unicode61` 存储（**无需自定义 C tokenizer**）。

- **结构**：`search_docs`（仅元数据，v2 起 contentless）= `doc_id INTEGER PRIMARY KEY`（映射 `tracks.id`）、`track_id TEXT NOT NULL UNIQUE`、`indexed_mtime` / `indexed_lrc_mtime` / `indexed_lrc_size` / `indexed_generation` / `schema_version`、`reading_tok TEXT NOT NULL DEFAULT ''`（v6：读音 bigram 原文副本，唯一例外，供分档兜底）；`search_fts`（`content=''`、`contentless_delete=1`、`tokenize='unicode61'`）12 列：`title_tok`、`artist_tok`、`album_tok`、`lyrics_tok`、`lyrics_tr_tok`、`lyrics_rom_tok`、`pinyin_meta_tok`、`pinyin_lyrics_tok`（v4：拼音按元数据 / 歌词分段）、`reading_meta_tok`（v5）、`filename_tok`、`initials_meta_tok`、`initials_lyrics_tok`（v4：首字母同样分列，v3 曾为单列 `initials_tok`）。
- **排序**：`ORDER BY bm25(search_fts, w_…)`，权重（列序一致）——title **4.0** / artist **3.0** / album **2.0** / lyrics **0.6** / lyrics_tr **1.0** / lyrics_rom **0.5** / pinyin_meta **2.0** / pinyin_lyrics **0.5** / reading_meta **2.0** / filename **1.0** / initials_meta **2.0** / initials_lyrics **0.5**。歌词列取低权重（文档频率天然偏高、长文本单曲内重复放大词频，容易让"歌词里恰好出现"压过"歌名就是它"），非零值保留"搜歌词找歌"；拼音 / 首字母歌词列与原文歌词同档，避免同一行歌词经两个派生列各命中一次导致权重翻倍。
- **列序 = bm25 权重序，冻结**（schema 变更只允许"改名 + 追加"，C# 侧同步 `FtsStore.FtsColumns` / `Bm25Weights` / `SearchQuery.MetadataColumns`，Dart 侧同步 `SearchIndex.expectedSchemaVersion`）。**元数据列白名单**：`title_tok artist_tok album_tok filename_tok pinyin_meta_tok initials_meta_tok reading_meta_tok`（v4 分列后 `scope=metadata` 才真正"只搜元数据"，v5 起读音列也在内）。
- **schema 版本**（`search_meta.schema_version`）：v1 external-content → **v2 contentless** → **v3 首字母独立列** → **v6 `search_docs.reading_tok`** → **v7 语言画像**（`search_meta` 新增 `has_japanese` / `has_korean` / `has_han` / `has_latin`，表结构不变，只为让既有库重建后拿到画像）；v4 / v5 的拼音 / 读音分列只动 FTS 列、未递增 schema；T2-9 只增 `search_meta.romaji_lyrics` 键（缺键按 false），schema 仍为 v7；变更即全量重建。
- **语言画像（v7）**：构建收尾从**索引内容列**（标题 / 歌手 / 专辑 / 文件名 / 歌词 / 译文 / 音译）的字符脚本统计四位，**不统计**派生的拼音 / 首字母 / 读音列（否则纯中文库会因拼音被误判含拉丁）；查询侧据此跳过不可能命中的兜底趟（无日 / 韩位 → 跳过读音趟；跨语言趟按候选脚本定向裁剪），纯英文库仍保留"爱 → love"方向；增量构建承接旧画像做 OR（宁可少裁，不误裁）。
- **首字母独立列的理由**：v2 把首字母串与全拼音节混在 `pinyin_tok`，首字母查询（`"wan"*`）会命中拼音音节（完 / 万 / 晚…）——30k 命中 29985/30000、单条 56 ms；拆列后 `{initials_tok} : "wan"*` 列过滤，命中集回归"真正以该首字母串开头的短语"。⚠ **多列过滤必须用花括号**：FTS5 里 `a b : expr` 是"列 `a` 后紧跟词元 `b`"，不是列集合，会**静默返回空集**（查询层从 Dart 下沉 C# 时曾漏掉花括号，首字母分支从不命中且黄金向量把 bug 固化）；已在 `SearchLayerTests.EscapingSafety` 守住该语法。
- `.lrc` 开关开启时侧车文本行并入 `lyrics_tok`（保留来源标记以便排歧）。**侧车列不在本库**：`.lrc` 原始文本与锚点（`lyrics_lrc*` / `lrc_mtime` / `lrc_size` / `lrc_checked`）在 **`library.db` 的 `tracks` 表**，由 scanner 写入，索引器只读。
- **为什么不用触发器 / external-content + 自定义 tokenizer**：① 分析器无法在纯 SQL 触发器里运行；② 自定义 FTS5 tokenizer 需 C 扩展且在**每个**连接注册（Dart + C#）；③ 两个写入者会让触发器同步易错。故 **indexer 独占写**，`search.db` 只读多连接（WAL）。快速对照基线：`tokenize='trigram'` 可零分析器起步，但对 <3 字符查询无效且无拼音 / 繁简。

### 5.3 构建策略、冷热分离与实现 B

构建策略（世代化）：构建到 `search.db.tmp` → `fsync` → **原子 rename** 替换 `search.db` → 删除旧世代。写入全程**顺序**（从零顺序分配页）且**分散到不同世代文件**，对 HDD / 闪存 / COW 文件系统（Btrfs/ZFS/APFS）的**写局部性**最友好；读路径读只读的旧世代直到切换；重建可立即重来；索引损坏 = 删除重建。

冷热分离：`play_count / rating / last_played` 等**高频小写**绝不进倒排索引——放独立的小可变表（B-tree / 追加日志）。搜索索引只接受**批量 / 低频**变更（导入、纠错）。这是本轮讨论最重要的设计规则。

实现 B（条件触发，未采用）：仅当 §7 实测 FTS5 在目标介质（尤其 HDD）上 checkpoint 随机回写导致 locality / 磨损不达标时，才在 `IndexStore` 之后实现自研 **KV 分离 LSM / append-only 段**（postings 进追加 value-log，`term→offset` 目录可变，后台 compact）。**后续结论**：存储已改为自研 **EraStore**（不可变段 + 前编码词典 + 块压缩倒排 + 提交槽，见 `local-search-indexer-rewrite-plan.md` §3.3.0），FTS5 与 §5.2 的结构已整体废弃。

---

## 6. 增量与一致性

源真值 `library.db`；indexer 只读它、写 `search.db`。**总开关门控**：增量调度**仅在总开关开启时**运行；关闭时既不构建也不维护，`search.db` 冻结（保留但不再更新），搜索回退 `LIKE`。

- **世代水位线**：scanner 每轮扫描递增 `scan_generation`（新增元数据表 `_scanner_meta(generation INTEGER)`）；`search.db` 记 `applied_generation` 与每篇 `indexed_mtime`。**脏集判定**（确定性）：`待处理 = 新增 或 file_mtime ≠ indexed_mtime 或 indexed_generation < applied_generation`；`待删除 = search_docs.track_id 不在 tracks 中`。
- **`.lrc` 侧车**（总开关 + 子开关均开启时）：`lrc_mtime / lrc_size` 变化 → 该曲重索引；关闭**子开关** → 侧车内容从索引移除（总开关关闭时整体冻结）；切换子开关即时触发一次增量收敛，无需手动「重建索引」。扫描完成后曲库层还会主动触发一次增量收敛（否则扫描新增曲目会漏）。
- **版本锚**：`analyzer_version` / `schema_version` 变化 → 强制**全量重建**（拼音 / 译文派生随之刷新）。本文档时代取值 `schema_version=7`（v7 语言画像）、`analyzer_version=11`（假名 / 谚文改子串分词）。
- **内嵌与侧车去重**：归一（去空白）后相同则**只取一份**（真实库 126/151 首逐字相同），避免同一段文本存两遍（体积 + bm25 词频翻倍）；部分重叠（侧车另带「作词 / 作曲」行）按并集处理；实测索引体积 2.61MB → 2.21MB（−15%，含假名去镜像）。
- `applied_generation < scan_generation` ⇒ 索引落后（可触发增量）。**read-your-writes 不保证**（索引是派生数据）：搜索可短暂落后，"改了标签但还没搜到"由空闲自动增量收敛。**崩溃恢复**：世代化构建保证 `search.db` 要么旧、要么新，不会半写。

---

## 7. 性能与平台（locality / 磨损）

25k 曲 × 2–8 KB 歌词 ≈ 50–200 MB 语料；bigram + 拼音 + 译文层后索引 ≈ 1.5–3× 语料；索引仍约为媒体体积的 **0.1–1%**（230 GiB 媒体 vs 数百 MB 索引）——"超量索引载不进内存"不成立。

**SQLite 的真实弱点**：WAL 写入是顺序的，但 **checkpoint 会把页按原页号写回主库原位 → 随机写**（HDD 寻道；闪存擦除块 RMW）。对策：**世代化构建** + **延迟 / 合并 checkpoint**（调大 `wal_autocheckpoint`，扫描结束一次性 `wal_checkpoint(TRUNCATE)`）+ 冷热分离。四类介质（HDD / eMMC-SD / COW FS / NVMe）的**共同分母**：顺序 + 批量 + 低频 + 轮转。

**测量（先量再定）**：分阶段计时 collect / read / parse / analyze（拼音 + 分层）/ write / merge / commit；写入量看 `/proc/self/io` 的 `write_bytes` 与外部 `iostat`；查询看 P50 / P95。**查询延迟不被拼音 / 翻译拖累**：拼音 / 繁简 / 译文全部在索引期计算；索引变大只增体积 / 构建时间，不增单次查询的算法复杂度（仍是 postings 归并 + 列过滤）。验收需实测开 / 关拼音与译文列的延迟差异（预期 < 2×，绝对值仍远低于 80 ms）。

---

## 8. 评估 harness（先做这一步）

目的：**用真实中文歌词量化"是否可用"，据此定分析器参数**，再决定存储。对照 4 种 analyzer——① Baloo 式（词边界 + 前缀，基线）；② FTS5 trigram；③ bigram（CJK）+ 拉丁整词；④ bigram + 拼音（全拼 / 首字母）+ 繁简 + 译文层。查询集为人工标注的中文子串 / 短语 / 拼音（全拼 / 首字母 / 混合）/ 错字 / 繁体 / 译文查询；指标为召回@k、MRR、NDCG@k、构建耗时、索引体积、查询延迟（开 / 关拼音与译文列）；产出**analyzer 规范定案**（n 取值、拼音粒度、多音字策略、字段权重）。

`app/core/indexer/bench/run_bench.sh` 默认 `PROFILE=full`（30000 曲 / 大词表 / 2 轮，约 15 min，峰值磁盘 ~1.5 GB），**但 full 需显式 `ALLOW_LONG_BENCH=1` 才放行**（持续满负载十余分钟，散热受限的机器可能强制关机）；日常用 `PROFILE=quick`（3000 曲 / 400 词 / 1 轮，约 2 min），**不得用于写正式基线数字**。`BENCH_WORK=<dir>` 可换工作目录；提交物只有 `REPORT.md`，其余生成物在 `.work/`（已 gitignore）；已有 `metrics.json` 时**可只重渲染报告**。

**8.0 语料真实度（判读延迟数字前必看）**：基准语料由**固定小词表**拼装（约 90 个词组 + 20 个标题），让常用词元命中**近乎整库**（`"wan"*` 29985/30000 = 100.0%、`"hello"` 96.3%、`"爱你"` 96.8%）。`ORDER BY bm25` 必须给全部命中打分，延迟与命中率近似成正比：同一查询在小词表上 `"wan"*` 命中 29985（100%）、top-50 排序 **36.1 ms**，在大词表（4000 词）上命中 19206（64%）、**11.4 ms**。真实曲库词表是数万到数十万级、命中率通常 1–20%，因此**`--vocab 0`（默认）只能当"最坏上界"**（宽命中延迟**不代表真实体验**），**`--vocab 4000` 是主判据**。实测 30000 曲、大词表、LIMIT=10000 下 pooled P50/P95 = **4.6 / 32.5 ms**，14 条代表查询全部落在 §2.2 预算内——此前"延迟超标"来自小词表语料，属**测量失真**。

**8.1 真实曲库实测**：规模 **165 首**（151 FLAC + 14 MP3）、5.6 GB、140 个艺术家目录；`.lrc` 侧车 **165/165（100%）** 全部 UTF-8（GBK 由合成用例 + AOT 回归覆盖，见 §4.4）；语言**日文为主**（PIKASONIC / ヨルシカ / 米津玄師 / 初音ミク …），52/165 标题含假名、82/165 歌词含假名；扫描全量 **0.35 s**、解析错误 **0**；索引全量 **~1.0 s**、体积 **2.21 MB**（假名去镜像 + 去重后，较修复前 2.61 MB −15%）；内嵌与侧车 151 首都有，其中 **126 首归一后逐字相同**（→ 去重）。召回抽查（生产同构表达式）：`くらりん` ⊂ `きゅうくらりん` 修复前 0 → **1**；`幸福` / `初音` = 19 / 4；歌词拼音 `mi jin`（列 `pinyin_lyrics_tok`）= 2（歌手 米津玄師，kanji 走**中文拼音**，对日文曲库是意外的便利）；`mjx` = 2；`scope=metadata` 下 `mi jin` = 2；`love` / 跨语言 `("爱" OR "恋")` = 11 / 85（跨语言支很宽 → 保持**兜底趟**语义）；`kurarin` / `kyuukurarin` = 1、`yorushika` → ヨルシカ = 2、`yone` / `kome` → 米津玄師 = 2 / 2；乱串 `zorozoro` = **0**（无假阳性）。索引体积（v5，含日文读音列）**2.28 MB**（v4 2.21 MB，读音只索引元数据故仅 +3%）。

---

## 9. 模块与集成

### 9.1 新原生模块 `app/core/indexer`（C# NativeAOT，与 scanner 并列）

```text
app/core/
  shared/lyrics/LrcReader.cs   # .lrc 解码（BOM→UTF-8→GB18030）+ 三层拆分 + 目录清单缓存
                               #   scanner 与 indexer 共用同一源文件（各自 csproj Compile Include）
  indexer/                     # indexer.csproj：net11.0 / NativeAOT / AllowUnsafeBlocks
    Program.cs                 # CLI: indexer build [--full] [--index-lrc]
    IndexerEngine.cs           # 增量调度 + 分层分析 + 写 FTS5（侧车只从 library.db 读）
    Analyzer.cs / Pinyin.cs    # 归一化 / bigram / 繁简 / 分层（核心）；汉字→拼音（全拼 + 首字母 + 多音字候选）
    FtsStore.cs                # IndexStore 的 FTS5 实现
    SearchQuery.cs             # 查询表达式编译（词法 / 拼音 / 首字母 / 读音 / 跨语言 / 模糊）+ CJK 变体
    SearchSession.cs           # 只读会话：六段渐进兜底 + bm25 + docId→trackId + 128 条结果 LRU
    indexer-ffi/Ffi.cs         # C ABI 导出；另有 build.sh / THIRD-PARTY-LICENSES.md / tests/
  scanner/                     # 既有扫描器：遍历目录时解析 .lrc 并写入 library.db
```

语言已定 **C#（NativeAOT）**、与 `scanner` 同栈（曾评估"分析器放 Dart 后台 isolate"，因与扫描器分属两套中文处理、大库构建更慢而**否决**）。

### 9.2 C ABI（历史形态，已被 `era_search_*` 取代）

`indexer_run(db_path, index_path, full, options_json /* {"index_lrc":false,"pinyin":true,"romaji_lyrics":false} */, on_progress, out_result, out_len)`、`indexer_cancel()`、`indexer_free(ptr)`、`indexer_analyze(text, field, out_tokens, out_len)`、`indexer_query(index_path, request_json, out_result, out_len)`、`indexer_query_close()`、`indexer_set_log_sink(sink, min_level)`。

`indexer_query` 的 JSON 契约（缺字段走默认值）：**请求** `{"query":"woaini","scope":"all"|"metadata","limit":200,"offset":0,"fuzzy":false,"minExact":1,"candidateCap":5000}`；**响应**（分数为 bm25，升序 = 越相关越前）`{"items":[{"trackId":"…","score":1.23}],"passes":{"pinyinLoose":0,"reading":0,"crossLingual":0,"fuzzy":0,"cjkFuzzy":0}}`；`passes` 只用于诊断 / 回归计数。**现行 ABI 为 `era_search_api_version` / `open` / `run` / `free` / `close` / `fallback` / `health` / `decorate` + `era_index_*`，见 `local-search-indexer-rewrite-plan.md` 附录 D。**

### 9.3 Dart 侧

`lib/services/search/`：`search_index.dart`（**薄 FFI 客户端**：组装请求 JSON → 查询 → 映射命中 / 兜底计数；只做 schema 探针）、`indexer_ffi.dart`、`search_models.dart`。注册：`NativeModule.indexer`（`native_lib_paths.dart`）、`native_library_registry.dart`、`native_integrity.dart`，**仅在总开关开启时 `acquire`**。

- **与 scanner 曲库的键联动**：索引只存 `search_docs.track_id`（= `tracks.id` = `md5(path)`），**不存路径**；查询侧经 `TracksDb.existingTrackIds` 剔除已不在 `library.db` 的陈旧 id 再按 id 取行 → 播放路径始终以 scanner 曲库为准（改名 / 移动即新父键，旧文档由增量按 `seen` 集删除、新文档按脏集加入）。收敛触发：`SearchService.reindex()` 除设置页「重建索引」外，还在**扫描完成且索引已就绪**时由曲库层调用（`indexReady` 为 false 时零成本）。**设置入口**：总开关 `启用本地曲库搜索索引`（默认关）+ 派生列子项（**全部默认关、编译内置**）：`索引 .lrc 侧车歌词`、`元数据拼音检索`、`歌词拼音检索`、`歌词首字母检索`、`生成歌词罗马音索引`；子项切换**只写偏好、不自动重建**（现有索引保留、下次重建生效）；另提供「重建索引 / 删除索引」。子项仅总开关开启时可用；关闭时 Dart 侧不打开 `search.db`、不调 `indexer_*` FFI。UI：音乐库搜索框 / 全局搜索接入（排序替换现有 `LIKE`），沿用 250 ms 去抖。
- **排行上限 `kSearchIndexRankLimit = 10000`（量化后保持不动）**：该值只决定取多少条有序 id，进而决定 `totalCount` 与可翻页数（`pageSize = 300`）。实测（30000 曲 / 大词表 / 生产同构 SQL）：**降 limit 精度无损**（`ORDER BY score LIMIT N` 是全排序前缀，`limit=300/900` 与 `10000` 的 top-300/top-900 逐条位置相同且可复现）；**但只省 20–30%**（pooled P50/P95：10000 → 35.9/74.3 ms；900 → 28.9/58.4；300 → 26.3/56.3；50 → 25.1/52.1），成本在"给全部命中打分"，降 limit 修不好 20 ms 预算；功能代价真实（`totalCount` = 命中 id 数，降 limit 让宽查询只显示 900 首 / 最多 3 页；补精确计数也不划算：`wan` 的 `count(*)` 13.3 ms、`rank(300)+count` ≈ 55.7 ms）。⇒ 保持 10000，真正的杠杆是降低命中宽度。**歌词命中行内片段**：结果因歌词命中（标题 / 歌手 / 专辑无字面高亮）时行内显示命中歌词窗口（次要样式、单行省略，`SongRow.lyricSnippet`）；片段在**页加载异步路径**批量取歌词算好缓存到 `LibraryState.lyricSnippets`，行渲染只同步查表；**拼音 / 首字母命中歌词无字面片段**（返回 null）。**「播放全部」在宽查询下下沉后台 isolate**：命中数 > 1000 时经 `Isolate.run` 调 `TracksDb.fetchByIdsTask`（同源 `listTracksByIds`，子 isolate 内 open/close）——实测 30000 曲库取 10000 行 ≈ **132 ms**（查询 61 + 构造 71），同步执行会卡 UI 一帧以上。

### 9.4 构建与打包

`app/core/build-linux.sh` / `build-macos.sh` / `build_windows.bat` 增加 `indexer` 步骤（镜像 scanner：`dotnet publish` + `libe_sqlite3`）；打包清单（含 Nix / installers）同步。

**许可证**：SQLite FTS5 = public domain（随 `libe_sqlite3`，与 scanner 同版本同实例）；**拼音 / 繁简 / 全角**采用 **`ToolGood.Words`**（**Apache-2.0**，版本固定 **3.1.0.3**），已按 [licensing.md](licensing.md) 核对并登记 `app/core/indexer/THIRD-PARTY-LICENSES.md`；NativeAOT 已验证可用（`<TrimmerRootAssembly Include="ToolGood.Words" />` 保根，`dotnet publish -p:PublishAot=true` 实跑通过）。GB18030 / GBK 解码用 .NET 内置 `CodePagesEncodingProvider`（无额外依赖）。自带数据表（pinyin / simp_trad / gb18030 / en_blocklist）与英文阻断表已删除，仅保留 `data/nfkc.tsv`、`data/accent_fold.tsv`、`data/variant_fold.tsv`，三张表均由纯 .NET 的 `tools/gen_tables` 生成，无 Python 运行时依赖。

---

## 10. 里程碑

| 阶段 | 内容 | 产出 |
|---|---|---|
| **P0** | 评估 harness + 查询集 | analyzer 参数定案（§8） |
| **P1** | 分析器库（bigram / 拼音 / 繁简 / 分层）+ 测试向量 | `Analyzer.cs` / `Pinyin.cs` + 单测 |
| **P2** | indexer 组件 + `FtsStore` + 增量 + **总开关 + `.lrc` 子开关** + FFI | `indexer build` 跑通、世代化产出 `search.db`；总开关默认关 |
| **P3** | Dart 查询（**拼音 / 译文 / 音译层**）+ UI 接入（**总开关默认关、按需加载**）+ 排序 | 开启后搜索可用并按相关度排序；关闭时回退 `LIKE` |
| **P4** | 增强：容错 / 短语 / 高亮 / 拼音模糊 | 质量打磨 |
| **P5** | **条件**：自研段引擎（§5.3） | 仅当 §7 测得 FTS5 不达标（后续以 EraStore 全线替代） |

---

## 11. 风险与开放问题

1. **译文 / 音译可得性**：内嵌标签通常只有原文，译文 / 音译可能在 `.lrc` 侧车中；本地是否有译文决定"翻译搜索"的真实覆盖率。**多音字策略**（主读音 vs 多候选膨胀）由 §8 评估定；**拼音 / 繁简库**许可证与 NativeAOT 兼容已解决（ToolGood.Words，Apache-2.0，3.1.0.3）。**`.lrc` 约定**：同名匹配 / 大小写不敏感；编码按 BOM → 严格 UTF-8 → **GB18030** → UTF-8 替换兜底；**体积 / 构建耗时**需大库（含拼音 + 译文 + `.lrc`）退化验证；**并发**多 isolate / 多次打开（WAL 只读多连接 OK、写独占）；**模块常驻**（NativeAOT 无法安全卸载，内存需可控）；**与在线搜索 UI 的边界**（与既有在线 `search_page` 的整合与结果分区）。
2. **跨语言检索**：T0（多语言层入库）+ T1（Unihan 释义查询扩展，单向**词级**、独立兜底趟）已部分实现；**T2**（向量检索 / MT，句级 / 语义召回、双向高覆盖）另立设计；已知风险：`.lrc` 分层歧义、释义精度、同形噪声、短语级未覆盖。**总开关默认关的语义**：关闭时 `search.db` 冻结（可保留），重新开启后须先按世代增量收敛，期间搜索可能短暂落后（派生数据，可接受）；首次开启的全量构建时间随库大小增长，需在设置页给出进度与「可随时关闭 / 回退」的提示。
3. **误召回 / 精度**：本文验收基线（§2.3 qbench）只衡量**召回**，不衡量"不该找到的混进来没"。已定位可复现机制：**单字查询 → 首字母支生成精确单字母匹配 → 整库命中**（`SearchQuery.cs:377-387` 对末词元 <2 字符不加前缀）+ **两字查询 → CJK 容错删一字 → 退化为单字查询**；另有 6 处索引侧污染入口（LRC 分层按行位置猜、内嵌/侧车并集、脏集只认 mtime、文件名混入拼音 / 首字母列、日文汉字走中文拼音、折叠链单向改写）。完整分析、参照实现（Navidrome `ftsQueryDegraded`、Typesense `min_len_1typo`、ES `Fuzziness.AUTO`、Lucene `maxQueryFrequency`、Meilisearch `ranking_rules`、Groonga `match_escalation`）、门控参数草案与**零改码只读诊断脚本**见 [local-search-recall-precision-audit.md](local-search-recall-precision-audit.md)。**在拿到真实 `library.db` + `search.db` 并跑完其 §7 诊断之前，不修改召回逻辑。**

---

## 12. 一句话总结

> 让歌词"搜得到"，靠的是 **analyzer（CJK bigram + 拼音 + 繁简 + 译文/音译分层）+ 查询语义 + BM25**，不是存储引擎。拼音 / 翻译是**索引期**成本，**不拖慢查询**。先做评估定分析器，再用 **FTS5（世代化、可替换）** 落地；自研存储只在 §7 实测证明 locality / 磨损不达标时才值得，且必须放在 `IndexStore` 接口之后。**整套能力默认关闭**（总开关 `启用本地曲库搜索索引`），用户手动开启后才加载模块 / 建库；关闭即回退现状 `LIKE`（§2.4）。
