# 本地曲库搜索：召回精度审计与参照方案

> 状态：**审计 + 首批门控已落地**（2026-11-16 诊断；2026-11-25 更新）。
> 本文件保留失效模式、结论与修复归属（机制细节以 `docs/search-spec-v1.md` 与
> `local-search-indexer-t314-gate.md` 为准，失效模式表已按现状更新状态列：M-4 由 S3 的 kind 桶序
> 修复，D-2 由行级去重部分缓解）。
> 范围：**仅本地曲库搜索**（`app/core/indexer/` + `app/lib/services/search/`）；在线多源搜索
> （`search_page` / 各平台 API）不在本文范围，那条链路的召回由服务端决定。
> 关联：[local-search-index-plan.md](local-search-index-plan.md)（架构与验收基线）、
> [local-search-indexer-references.md](local-search-indexer-references.md)（外部参照与许可证结论）、
> [cross-lingual-search-upgrade-plan.md](cross-lingual-search-upgrade-plan.md)（跨语言增强）。
> 触发问题：用户反馈「没有可匹配的媒体时仍返回大量无关结果」，以及「搜『爱』出现『恨』」。

## 1. 结论摘要

1. **「爱 → 恨」不是语义替换。** `爱` 的跨语言候选是 `fond / like / love`，`恨` 的是
   `dislike / hate / hatred / resent`，**交集为空**（`data/def_hanzi2en.tsv` 中
   `7231 → "fond like love"`、`6068 → "dislike hate hatred resent"`）；单字查询也不触发 CJK 容错
   （`CjkVariants` 要求中文字序列长度 ≥2）。该现象只可能来自宽覆盖误命中或索引内容污染。
2. **真正可确认的严重缺陷是「单字查询无门控」**：主趟首字母支对单个汉字生成**精确单字母**匹配，
   而单字母 token 在真实曲库里密集存在（歌词整行「啊 / 哦 / 嗯」、文件名 `track01`、单字标题
   `A`/`I`/`K`）；第二放大器是 CJK 容错「删一字」，把两字查询退化成两次单字查询。
3. **另有独立的一类致命问题**：字面零命中仍返回大量无关结果——读音支（拼音 / 首字母）在字面
   0 命中时仍无条件生效，4.8 万首库里搜一个不存在的生僻字可达 17,955 条（占全库 36.8%）。
4. **架构层面缺四样东西**（Meilisearch / Lucene / Elasticsearch / Typesense / Solr / Navidrome 均
   内置）：按匹配类型分层（不共用同一 BM25 池）、短查询门控（词长 / 字数不够不许放宽）、多词最少
   命中数（而非「整趟跑 / 不跑」）、命中原由归因（ABI 只回 `docId/trackId/score`）。
5. 索引侧另有 6 处污染入口（§2 D-1~D-6），其中 **D-3 脏集判定只认 mtime** 与 **D-4 文件名混入
   拼音 / 首字母列** 影响面最大，且都可独立验证。

## 2. 失效模式与修复归属

查询侧（M）：

| ID | 问题 | 结论 | 修复归属 |
|---|---|---|---|
| M-1 | 单字查询命中整库 | 首字母支对单字生成精确单字母（`恨 → h`、`爱 → a`），与查询语义无关：`恨` 与 `黑` 的首字母支返回完全相同的集合；合成库 400 首搜 `痛` 主趟 400/400 | ✅ `MinInitialsBranchLength = 2`；后续 §3.1 单字不生成读音支 |
| M-2 | 短拼音前缀过宽 | `恨 → hen*` 命中 `henry`；单音节 + 前缀是最大噪声源（`心` 拼音支 +11,686、`雨` +12,541） | ✅ 单字读音支门控 + §3.7 变体预算；df 门控未做 |
| M-3 | 两字查询退化为两次单字 | CJK 容错「删一字」且每个变体重新编译拼音 / 首字母支 | ✅ `MinCjkFuzzyLength = 3`；多词走丢词降级（§3.5） |
| M-4 | 首字母 / 拼音命中压过词法命中 | 同池 BM25 且 `initials_meta = 2.0` 与 `pinyin_meta` 同档；噪声的召回集合本身与查询无关，加权只是让噪声排得更前 | ✅ S3 起改为 **kind 桶序**（exact/phrase/prefix/partial < pinyin < initials < typo），T3.11 起字面精确度 / 字段桶也进入排序 |
| M-5 | 跨语言释义对单字无条件发散 | 单字逐字查 `def_hanzi2en`，一个查询能带出 3–8 个释义词 | ✅ `MinCrossLingualCjkLength = 2` |
| M-6 | 「一命中就停」掩盖更好结果 | `MinExact = 1` 双向生效：主趟有 1 条弱命中就停、0 条则一路放宽 | ◐ 部分（Q4 `RequireStrongKindForShortCircuit` 让 `Partial` 不再短路） |
| M-7 | 结果无归因，无法排障 | ABI 只有 `docId/trackId/score` | ✅ `SearchHit.Pass` + JSON `pass` 字段 + Dart `LocalSearchPass`（支级归因仍缺） |
| M-8 | 索引残留（D-1~D-3） | 部分重叠层两份入索引；脏集只认 mtime | ◐ D-4 已修、D-2 由 T3.5 行级去重部分缓解、D-1 / D-3 未改 |

索引侧（D）：

| ID | 问题 | 机制 | 现状 |
|---|---|---|---|
| D-1 | LRC 分层**按行位置猜** | 同一时间戳第 1 行 = 原文、第 2 行 = 译文、第 3 行 = 音译，仅用「是否纯拉丁」做一次对调修正 | ✅ 2026-11-28 改为按文字脚本判定（含假名 / 谚文的行优先当原文），播放侧（LRC / TTML）同步修复 |
| D-2 | 内嵌 + 侧车**并集** | `JoinLayers` 只在**完全相同**时去重，部分重叠（旧版歌词 + 新版侧车）两份都入索引 | ◐ 行级去重缓解，部分重叠仍保留旧独有行 |
| D-3 | 脏集只认 `file_mtime` + lrc `mtime/size` | 标题 / 歌手 / 歌词被改写但 mtime 未变 → 旧词元永久保留 | ◐ S6 增 DocStore v6 `meta_hash` 覆盖元数据；直接改 `tracks.lyrics` 且不动 mtime 仍漏 |
| D-4 | **文件名混入拼音 / 首字母列** | `CombinePinyin(title, artist, album, filename)` / `CombineInitials(...)`：文件名已独立进 `filename_tok`，却又进 `pinyin_meta_tok` / `initials_meta_tok` | ✅ 已去掉 filename 参数（`AnalyzerVersion` 12→13），`filename` 仍进 `filename_tok` 与 `reading_meta_tok` |
| D-5 | 日文汉字标题走中文拼音 | `AddCjkSegment` 对 `米津玄師` 出 `mi jin xuan shi`，纯汉字日文标题不产读音列 | ⬜ 未改（产品决策 N10，需 per-track 语言画像） |
| D-6 | 折叠链单向改写 | NFKC → accent fold → variant fold → ToolGood 繁简，链式改写可能改动原意 | ⬜ 未改（需可回溯日志做诊断） |

### 2.1 真实库诊断基线（S0，只读）

数据来源：一份他人服务器的 `search.db`（48,759 首，`schema_version=7` / `analyzer_version=12`，即
**D-4 修复前**的索引）+ 同库导出的查询历史表（1,262 条真实查询，唯一 1,162 条）。该库的价值是
「修复前的基线」，不能用来验证 D-4 修复是否生效。

单字查询（本类问题的实貌）：

| 统计项 | 真实值 |
|---|---|
| 唯一单字查询 | **98** 条（占全部唯一查询 8.4%） |
| 命中数中位数 | **9,242 首**（占全库约 19%） |
| 命中数最大 | **29,613 首**（`新`，占全库 60.7%） |
| 命中 > 5,000 / > 1,000 的 | **78 / 98（79.6%）** / **94 / 98（95.9%）** |
| 命中 0 的 | **1 / 98**（`。` 标点） |

单字符 token 覆盖率实测最高仅 3.65%（`s` 1,778；`a` 1,465、`b` 1,340、`x` 1,191），**没有单字母
超过 5%** —— 说明「单个 token 覆盖率」不是合适的指标：真正的放大器是「首字母支把任意单字母当成
召回条件」，与 token 自身频率无关。D-4 残留（旧库 v12）：`initials_meta_tok` 与 `pinyin_meta_tok`
各有 **648 个**含数字的 term，累计 **13,975** doc 引用，头部是 `2 / 1 / 3 / 4 / 27 / 2024` 这类
纯数字（文件名 / 年份混入）。

### 2.2 三条放大器（原审计未列出）

- **N-1（确认为 bug）`metadata=false` 时词法支没有列过滤**：`JoinBranches` 只在 `metadata == true`
  时套 `{MetadataColumns} : (...)`；拼音支与首字母支自身带列过滤，所以 `scope=all` 下唯一会扩散到
  歌词列的就是词法支。真实库放大：`爱` 2,012 → 12,620（6.3×）、`黑` 246 → 2,548（10.4×）、`恨`
  38 → 1,311（34.5×）。Dart 侧 `LocalSearchScope.all` 是默认值，绝大多数真实查询都走这条放大路径。
- **N-2 单字全角 / 半角、标点的空召回边界不一致**：`。` 与 `.` 在分析器里归一行为不同，标点类输入
  的分词结果不稳定（98 条里唯一 0 命中的就是 `。`），属低优先级但应补进负例集。
- **N-3 `--session` 的 `pass` 归因对单字查询不可用**：单字查询的 `passes` 全为 0、每条命中都是
  `lexical`，因为 `CompileMatch` 把词法 / 拼音 / 首字母三支平铺 OR 后交给同一趟，归因只在「趟」
  级别。后续修正方向是把 `SearchPassNames.Lexical` 拆成 `lexical` / `pinyin` / `initials` 三值，或
  给 `SearchHit` 增加 `branch` 字段（成本远低于 `field` 级归因）。

## 3. 已落地机制（按落地顺序）

### 3.1 读音支脚本分流门控

规则：查询**不含 CJK** → 允许读音支（拉丁输入 = 明确用拼音找歌）；含 CJK 且**字数 ≥2** → 允许；
含 CJK 且**字数 = 1** → 不生成拼音支 / 首字母支。

关键设计取舍：**不能**按「字面是否 0 命中」判断——`qingtian` / `yewang` 字面同样 0 命中，但它们是
合法拼音检索；**脚本才是可区分的信号**（噪声侧 17,955 条 / 37% 来自 CJK 单字 + 拼音支）。单字拦截、
多字放行的依据是 `鬱 → yu` 是 2 字符共享前缀必然泛滥，而 `周杰伦 → zhou jie lun` 三音节组合足够独特。

真实库（48,759 首）效果（修复前 → 修复后）：

| 查询 | 拼音 / 首字母 | 字面命中 | 修复前 | 修复后 |
|---|---|---|---|---|
| `鬱` | `yu` / `y` | 0 | 17,955（占全库 36.8%） | **479**（字面真含「郁」） |
| `籲` | `yu` / `y` | 0 | 11,848（24.3%） | **11** |
| `迌` | `tu` / `t` | 0 | 5,675 | **0** |
| `龗` | `ling` / `l` | 0 | 5,331 | **0** |
| `靐` | `bing` / `b` | 0 | 4,159 | **0** |
| `驫` | `biao` / `b` | 0 | 2,279 | **2** |
| `鸞` | `luan` / `l` | 0 | 1,743 | **21** |
| `齉` | `nang` / `n` | 0 | 224 | **0** |
| `龘` / `鱻` | 无读音 | 0 | 0 | 0（对照组，必须仍为 0） |

合法检索 `qingtian` 369 / `yewang` 159 / `zhoujielun` 376 / `xingfu` 1,277 / `周杰伦` 479
**全部不变**；单字高频字顺带收敛（`心` 29,613 → 14,279、`雨` 17,955 → 5,414、`爱` 13,978 →
12,620）。`愛` 未变的原因是繁体折叠为简体 `爱` 后，其**词法支本身**命中 12,620 条（`lyrics_tok`
真含「爱」），属正确命中而非本次要消除的噪声。

### 3.2 单字查询列门控与按脚本分列

第一版（`RequireMetadataForSingleChar` / `RestrictSingleCharToMetadata` / `VisibleCharCount()`）：
词法词元去重后可见字符数 == 1 时限定 `MetadataColumns`（title / artist / album / filename /
pinyin_meta / initials_meta / reading_meta）。真实库放大倍数：`恨` 仅元数据 38 vs 全列 1,311
（**34.5×**）、`黑` 246 vs 2,548（10.4×）、`爱` 2,012 vs 12,620（6.3×）；落地后 `爱` −84%、
`心` −92%、`雨` −86%、`黑` −90%、`不` −88%、`回` −93%、`全` −95%、`少` −91%、`鬱` −81%、`籲`
清零；多字 / 拼音查询全部不变。

第二版按脚本分列（派生转写列对汉字恒为 0 命中，但对拉丁单字意义不同）：

| 查询类型 | 列集合 | 理由 |
|---|---|---|
| **汉字单字** | `SearchQuery.VisibleTextColumns`（`title_tok` / `artist_tok` / `album_tok` / `filename_tok`） | 派生转写列对汉字恒 0 命中，收窄只是语义明确 |
| **拉丁单字** | `SearchQuery.SingleCharLatinColumns`（上述 + `initials_meta_tok`） | 保留真实首字母检索（`z` → 711 首），排除无区分力的拼音列（`a` 曾 2,109 首） |

列过滤作用于**整个 OR 表达式**，所以词法支 `"z"` 也会在 `initials_meta_tok` 命中——恰等价于首字母
检索，而 `MinInitialsBranchLength = 2` 仍生效（不生成独立支）。拉丁单字效果：`a` 2,473 → 1,465
（−41%）、`e` 1,702 → 363、`o` 2,022 → 255、`s` 1,778 不变（本身来自首字母列）。

### 3.3 精确 / 前缀分层

末词编译为 `("love" OR "love"*)` 而非 `"love"*`。**精确词是前缀词的子集**，OR 不增加命中，但 bm25
会因精确词更高 IDF 把字面命中排前。真实库：`love` 精确 947 首、前缀 1,297 首（350 首仅前缀命中）；
改动前后命中集合**逐项零变化**（`love` 1,297 / `night` 512 / `周杰伦` 479 / `qingtian` 369 /
`爱如潮水` 18 / `夜曲` 2,039 / `爱` 2,012 / `心` 1,142），排序改善（`love` 的 19523 从第 5 位升到
第 1 位，改动后 top-3 与「仅精确查询」完全一致；拼音查询 `qingtian` 完全不变）。只在**主趟**有意义，
兜底趟本就是放宽语义，保持不变。

### 3.4 去中间字 unigram（唯一改索引内容的优化）

CJK 段只索引 **bigram + 段首 unigram + 段末 unigram**，中间字仅由 bigram 覆盖；查询侧单字改为前缀
`字*`。必须保留首尾：只有 bigram 时段末字彻底查不到（它只作为某 bigram 的第二个字符存在）。
`「我爱北京」` → bigram `我爱 / 爱北 / 北京` + 首尾 `我 / 京`，故 `我*` / `爱*` / `北*` / `京*` 均可命中。

- 单字 unigram 的 df 是噪声的结构性根源：真实库 `的` 20,787（42.6%）、`我` 14,727、`心` 13,916、
  `你` 12,886、`爱` 12,120；而以其开头的 bigram 最大只有 5,631（约单字 df 的 27%）。
- **体积预期修正**：v13 257 MB → v14 256 MB（20k 首语料），几乎不变；`title_tok` 单字 term
  2,330 → 1,852（−20%）。原先「降 30%」是误读（那个数字来自 bigram → trigram 对比）。
  **收益在召回质量，不在空间。**
- 召回不丢：真实库（115 首，日中混合）中间字仍可召回（`跳` / `到` / `要` / `轻` 各命中 1 首），
  因为 `心跳` 这类 bigram 存在、前缀 `跳*` 命中它——这正是设计意图。
- 改动点：`AnalyzerVersion` 13 → **14**、`KeepCjkEdgeUnigrams` 开关、`AddCjkSegment` 只建首尾
  unigram；`SearchQuery.IsSingleCjkChar()` + `LexicalBranch` 对独立成块的单字改走 `PrefixTerm`。
  回退：`KeepCjkEdgeUnigrams = false` + `AnalyzerVersion = 13` + 全量重建。

### 3.5 丢词降级（减词 / 方向 / 字段亲和度）

三种放宽方向里只有「减词」是安全的（仍字面匹配，只是少约束）。实现要点：丢词趟插在**主趟之后、
拼音宽松之前**；只丢**末词**或**首词**（按脚本定方向）；**至少留 1 个词**（丢到 0 等于返回任意
结果）；按**原始查询串的空白**切词（不能用 `tokens.Lexical`，CJK 已被展平成 bigram，词边界丢失）；
丢词后只重跑主趟，不顺带引入跨语言 / 容错；表达式与原始相同时返回 null 避免空转。

- **方向修正**：照搬 Meilisearch `Last`（从末词往前丢）在中文「歌手 歌名」写法下会**先丢歌名**
  （`周杰伦 晴天` → 只剩「周杰伦」，返回该歌手全部歌）。改为按脚本：含 CJK 丢首位 → 尾位，纯拉丁
  沿用尾位 → 首位。
- **逐轮尝试**：只改方向还不够——丢掉歌名后靠歌手仍能返回 17 条，永远轮不到「保留歌名」的丢法。
  改为遍历候选、命中达到 `MinExact` 即停。
- **字段亲和度**：位置仍不是可靠信号（`晴天 周杰伦` 反序常见）。改为探测
  `titleHits = COUNT(MATCH '{title_tok} : ...')` 与 `artistHits`，按「歌名倾向 = titleHits −
  artistHits」**升序**丢词（倾向低的先丢，歌名最后才丢），倾向相同则保持原候选顺序。真实库：
  `晴天` title 22 / artist 1、`十年` 24 / 0 判为歌名，`周杰伦` 0 / 0 信息不足退回位置顺序；两种
  写法都能保留歌名。成本：每词 2 次 `COUNT`，且仅在主趟 0 命中需要丢词时执行（罕见路径，实测
  1.08–1.22 s 与常规查询持平）。
- 实测（真实 115 首库）：`心跳 zzzz不存在` 12 条、`晴天 zzzz不存在` 4 条、`初音 zzzz不存在`
  32 条，全部 `dropTokens=1`，**全程没有触发拼音 / 跨语言 / 容错趟**；关掉 `AllowDropTokens` 后
  同一查询降级成「拼音宽松 + 跨语言释义」（`pinyin=1 cross=1`），正是要消除的不安全路径。
- 未做：按词频丢（Meilisearch `Frequency`）、一次丢多个词的组合搜索（成本指数增长）。

### 3.6 歌词列降权

两个放大机制叠加在歌词列：df 极高（`晴天` 在标题只命中 22 首、歌词 225 首，10×；单字 `的` 覆盖
42.6%）＋ bm25 的 TF 项（歌词长、单曲内重复多）。降权：`lyrics_tok` 1.5 → **0.6**、
`pinyin_lyrics_tok` 1.5 → **0.5**、`initials_lyrics_tok` 1.5 → **0.5**（元数据列不变：title 4.0 /
artist 3.0 / album 2.0 / pinyin_meta 2.0 / initials_meta 2.0）。取 0.6 而非 0 是因为「搜歌词找歌」
是真实特性，完全归零会让歌词独有的词搜不到。效果：`晴天` 的「标题 + 歌词双命中」曲目从第 1 位
掉到第 7 位；`love` 排第一的从纯歌词命中变成纯元数据命中；`米津` 前二从双命中变为纯元数据命中；
`夜曲` / `night` 的 top-5 完全不变。歌词独有词仍可召回（`倔强` 元数据 3 / 歌词 230、`温柔` 52 /
1,432、`拥抱` 29 / 1,083）。权重是查询期参数，**无需重建**。

### 3.7 拼音变体总预算

`MaxPinyinVariantsPerSyllable = 4` 限制了每音节，但**音节数没有上限**（`shanghai shanghai
shanghai` 无预算时 18–24 个变体）。新增 `DefaultMaxPinyinVariants = 16`（跨音节累计），**从尾部音节
开始消耗预算**（尾部音节通常最不确定，首音节承载主要语义）。预算耗尽后剩余音节退回纯原形。
性能本不是瓶颈（真实库实测 < 0.25 s），这项的真实价值是**限制模糊音扩展的语义发散度**。常规
2–3 音节查询完全不受影响（`qingtian` 369 / `yewang` 159 / `zhoujielun` 376 / `xingfu` 1,277 /
`shanghai` 881 / `nihao` 438 / `yueguang` 773 全部不变）。对照 Meilisearch 的限制对象是「一个词派生
出的候选词数」（150 / 50），我们限制的是「一次查询展开的变体数」，取值远小的原因是本地万级曲库 +
拼音音节仅约 400 个且高度重合。

### 3.8 首字符错误算 2 错

编辑距离 ≤1 里「改变首字符」的替换最不可靠（`night → might` 往往是完全不同的词）。本项目只有 ≤1
一档、没有 2 错档，所以「降级到 2 错」等价于**不生成**该变体（`FirstCharTypoCostsTwo`，替换循环起点
改为 1）；删除（`helo → hello`）、相邻换位（`hlelo → hello`）、非首字符替换（`hello → hallo`）保留；
拼音模糊音（`zh/z`、`n/l`、`f/h`）走独立的 `PinyinFuzzyVariants`，是已知方言混淆规则，不受影响。
真实库影响几乎为零（`nittel` 0/0、`wight` 1/1、`nello` 3/3、`mightt` 17/17、`night` 512/512）——
我们的替换表是受限字母表（每字母 2–4 个候选），不像 Meilisearch 用完整 FST 枚举。**这条属于预防性
收紧**，价值在消除一类语义失真，用黄金向量锁定行为而非依赖召回量对比。

### 3.9 归因与评测基线

- **命中原由归因（M-7）**：最小可行改动是扩展 ABI 返回值（不改 schema、不重编索引），每条命中附
  `pass`（`lexical` / `pinyin` / `initials` / `reading` / `crossLingual` / `fuzzy` / `cjkFuzzy`）与
  可选 `field`（命中的列）。实现路径只有「逐趟返回」一条：`contentless_delete=1` 的 FTS 无法回读
  原文（这也是 `reading_tok` 需要单独存副本的原因），`highlight()` / `snippet()` 不可用；`field`
  若要精确，只能靠逐列复核（候选集已 ≤ limit，成本可控）而不是给命中列另存元数据。
- **评测基建缺口**：qbench 金标准是「曲库文本字面包含目标字串」，**天然测不出误召回**——只衡量
  「该找到的找到了没」，不衡量「不该找到的有没有混进来」。必须补的负例集（每条都应 P@k 与「返回
  总数」双断言）：① 曲库无「爱」字 → 搜 `爱` 必须返回空；② 曲库有「恨」无「爱」→ 不得返回那首
  「恨」；③ 曲库仅有单字母标题（`A`/`I`）→ 搜 `爱` 不得返回它们；④ 曲库仅英文歌 → 搜中文单字
  应为空（除非启用了跨语言且显式断言释义命中）；⑤ 两字查询无命中不得退化为单字结果；⑥ 含单字母
  token 的歌词（整行「啊」）不得因首字母支全库命中；⑦ 多词部分不命中（`夜 雨 恨`）必须按「最少
  命中词数」返回而非整库放宽。已落地的正负例回归为 `SearchLayerTests.RecallPrecisionGates`，且每条
  新负例都用「关开关 → 用例失败」验证过有效性。
- **量化口径**：改动效果用「单字查询命中数中位数」与「top-10 是否包含字面命中」对比，基线为 98 条
  单字查询中位 9,242 / 79.6% 超 5,000，避免再用感觉评估。

## 4. 现行规格里的定位：桶序 / 单字门控 / 精确度-邻近度

审计的失效模式清单最终沉淀为三条现行机制（细节见 `docs/search-spec-v1.md`）：

1. **kind 桶序**（修 M-4）：排序先按匹配类型分桶，**不再让不同匹配类型同池比 bm25**——
   `exact / phrase / prefix / partial < pinyin < initials < typo`。这是审计「按匹配类型分层」诉求的
   落地形态，替代了早期「分层排序需改引擎」的判断。
2. **单字门控**（修 M-1 / M-2 / M-5 / M-3）：`MinInitialsBranchLength = 2`（不生成单字母首字母支）、
   `MinCrossLingualCjkLength = 2`（单字不掉头走释义）、`MinCjkFuzzyLength = 3`（两字不删字）、
   `MinFuzzyWordLength = 3`（2 字符拉丁词不做编辑距离）、`RequireLatinForReadingBranch` /
   `ReadingBranchMinCjkLength = 2`（CJK 单字不生成读音支）、`RequireMetadataForSingleChar`（单字限
   列）+ 按脚本分列（汉字 → 可见文本列，拉丁 → 加首字母列）。
3. **字面精确度与邻近度**（修 M-4 的排序细粒度）：DocStore v3 归一列 + 精确度档位（`Equal` / 前缀 /
   包含 / `None`）+ 词组邻近度进入桶序；5k narrow 桶 P@1 0.333 → 0.667、MRR 0.611 → 0.778、NDCG
   0.710 → 0.833，30k eval 逐项不变（S4 起 NDCG@10 0.9827 / P@1 1.000）。Q2 把邻近度扩到歌词原文 /
   译文 / 音译 / Mixed / Reading / Fuzzy，候选 ≤ cap 才读位置块（5k p50 1.80 → 1.77 ms、p95 13.35 →
   11.33 ms）。

务必保留的边界：**精确度只回答「字面是否整行 / 整词相等」，不存原文，因此前缀 / 包含之外的语义
无法恢复**；读音支与字面支必须可区分（靠 kind 桶，而非靠权重）。

## 5. 门控常量一览（评审对照代码用）

| 常量 | 值 | 作用 |
|---|---|---|
| `SearchQuery.MinInitialsBranchLength` | **2** | 单字母首字母串不生成首字母支（M-1） |
| `SearchQuery.MinCrossLingualCjkLength` | **2** | 单字丢掉「汉字 → 英文释义」方向（M-5） |
| `SearchQuery.MinCjkFuzzyLength` | **3** | 两字查询不生成删字 / 换位变体（M-3） |
| `SearchQuery.MinFuzzyWordLength` | **3** | 2 字符拉丁词不做编辑距离扩展（取 3 而非 4，因取 4 会砍掉 3 字符词的拼音召回，回归用例 `FuzzyVocabularyRecall` 是唯一覆盖） |
| `SearchQuery.RequireLatinForReadingBranch` / `ReadingBranchMinCjkLength` | **true** / **2** | CJK 单字不生成拼音 / 首字母支 |
| `SearchQuery.RequireMetadataForSingleChar`、`VisibleTextColumns`、`SingleCharLatinColumns` | 开 / `title_tok artist_tok album_tok filename_tok` / 上述 + `initials_meta_tok` | 单字限列 + 按脚本分列 |
| `SearchQuery.AllowDropTokens` / `DropTokenCandidates` | 开 / 按脚本定方向 | 丢词降级与方向（§3.5） |
| `SearchQuery.DefaultMaxPinyinVariants` / `MaxPinyinVariantsPerSyllable` | **16** / **4** | 拼音变体总预算 / 单音节上限 |
| `SearchQuery.MinPrefixTokenLength` / `FirstCharTypoCostsTwo` | **3** / **true** | 前缀最小长度 / 首错算 2 错 |
| `AnalyzerVersion` | **12 → 13**（D-4）→ **14**（去中间字 unigram） | 索引内容变化，需全量重建 |

**刻意未修的**（避免在无真实数据时用感觉换召回）：`MinFuzzyWordLength` 取 3 而非 Typesense 的 4；
首字母支**整体保留**（只是不支持单字母，`qt` / `wan` 等真实检索不受影响）；跨语言支对 ≥2 字释义
**完全保留**（单字发散是主要噪声源）。

## 6. 红线与回退

红线：**不换引擎**（机制都在查询编译 + 排序层）、**不引入服务本体**（Meilisearch / Typesense /
PGroonga 只作规则参照，桌面端不内嵌）、**不靠调 `limit` 降噪**（`limit` 只影响取多少条，不改变命中
集合）、**任何门控改动必须先有负例向量**（曲库无「爱」字 → 搜 `爱` 必须返回空；曲库有「恨」无「爱」
→ 不得返回那首「恨」；两字无命中不得退化为单字结果；含单字母 token 的歌词不得因首字母支全库命中；
多词部分不命中必须按最少命中数返回）、**凡涉及 `AnalyzerVersion` 的改动攒批**。

回退清单：

| 改动 | 回退方式 | 需重建 |
|---|---|---|
| 单字母首字母支门控 | `MinInitialsBranchLength` 改回 1 | ❌ |
| 单字跨语言门控 | `MinCrossLingualCjkLength` 改回 1 | ❌ |
| 两字 CJK 容错门控 | `MinCjkFuzzyLength` 改回 2 | ❌ |
| 短词模糊门控 | `MinFuzzyWordLength` 改回 1 | ❌ |
| 单字列门控 / 读音支门控 | `RequireMetadataForSingleChar` / `RequireLatinForReadingBranch` 关闭 | ❌ |
| 丢词降级 | `AllowDropTokens = false` | ❌ |
| 歌词列降权 | 三个值改回 1.5 | ❌ |
| 拼音变体预算 | `DefaultMaxPinyinVariants` 调大（等价取消） | ❌ |
| 首字符算 2 错 | `FirstCharTypoCostsTwo = false` | ❌ |
| 去中间字 unigram | `KeepCjkEdgeUnigrams = false` + `AnalyzerVersion = 13` | ✅ |
| 文件名退出拼音 / 首字母列（D-4） | 恢复 `CombinePinyin/CombineInitials` 的 filename 参数 + `AnalyzerVersion` 回 12 | ✅ |
| 趟次归因（`pass` 字段） | 删 `SearchHit.Pass` 与 JSON 字段（Dart `LocalSearchPass` 可保留，缺省 lexical） | ❌ |

## 7. 未决

1. **首字母支是否恢复单字母检索**：现禁用；若确有用户用 `a` 搜「爱」，可改为降档而非禁用。建议先
   统计 `services/search/query_log.dart` 记录里的单字母查询占比与命中数。
2. **D-1 保守化会掉多少召回**：需真实双语 LRC 覆盖率数据。
3. **高频 term 阈值 1%（Lucene 默认）对中文是否合适**：中文 bigram 的 df 分布与英文词差异极大；且
   实测 1% 在中文拼音列上不成立（`qingtian` 的 `qing` 4.08% 与 `鬱` 的 `yu` 7.93% 都会被砍，前者是
   合法检索），**df 阈值无法单独区分二者**，需配合脚本分流。df 门控机制已在 Q8 落地但默认关闭。
4. **`MinExact` 改语义会影响 UI 的「结果数」显示**（`totalCount` = 命中 id 数，
   `library_store_pager.dart`），需同步确认；Q4 已把「弱命中短路」改为仅在无强 kind 时继续。
5. **跨语言支对单字禁用后，「英文搜中文单字」是否还有价值**：「拉丁词 → 汉字」方向未受影响，被禁用
   的只是「汉字单字 → 英文释义」；若反方向也有噪声，可同样加字数门控。
6. **CJK 容错提到 3 字后，「两字打错」是否仍有召回需求**：两字删一字必然退化为单字（正是本次修复
   的点）；若真实数据显示两字错字常见，可改为「仅换位、不删除」的两字变体（换位不改变字数）。
