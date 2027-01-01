# 跨语言搜索增强灰度计划

> 状态（2026-11-25）：**T1 系列已全部落地**；S4 的 **T4.1 策展专名表**（`data/lexicon_cross.tsv`，
> CC0-1.0、自建 seed）、**T4.2 LRC 分层置信度**、**T4.3 数据包 manifest / 同源校验** 已实施。
> 策略：在索引器内分批落地纯规则跨语言技术，全部做在既有「渐进兜底趟」架构内，不加常驻查询成本；
> 每项实施前过 §3 门槛。

## 1. 现状（勿重复建设）

查询侧已是六段渐进架构（`app/core/indexer/SearchSession.cs`；Dart `search_index.dart` 只是薄 FFI
客户端）：主趟（精确表达式）→ 拼音宽松（漏字 / 换位）→ **日文 / 韩文读音兜底**（拉丁词元 bigram
AND 到 `reading_meta_tok` / `lyrics_rom_tok`）→ **跨语言兜底**（`love` → `"爱" OR "恋"`，Unihan
释义）→ 模糊兜底（编辑距离 ≤1，词典化）→ **CJK 容错**（删除 / 换位变体）。另有受限替换容错
（元音互替 / 邻键，变体预算 500）与「3 字符起前缀」门控。

已通的「中文 → 日文歌」通路：拼音（`Pinyin.FromCjkRun` 对任意 Han 段出拼音，`新宝島 → xinbao dao`
进 `pinyin_meta_tok`）、异体 / 新字体归一（T1-7）。**词义级不可行且列为非目标**（无翻译词典，只能靠
歌词译文层 `lyrics_tr_tok` 兜底）。

## 2. T1 已落地机制（按优先级）

| 项 | 机制与入口 | 关键事实 |
|---|---|---|
| T1-1 罗马音规范形 | `RomajiCanonical.Apply` 在读音列索引期与拉丁查询侧**双端归一**（sh→s、ch→t、ts→t、fu→hu、j→z、长音折叠 ou/oo→o、促音折叠、`ん`+元音→`nn+元音`；查询侧对 `n`+元音额外给放宽变体 OR） | **AnalyzerVersion 6→7** 触发全量重建；`shitsuke` ≡ `situke` 同时命中 |
| T1-2 助词双写 | `data/kana_romaji.tsv` 给 `は` 增 `wa`、`へ` 增 `e`（`を` 原有 `o/wo`），索引期同假名段内双写；同时修复「局部窗口变体从未生效」（改为按假名单元直接转写并去重） | **AnalyzerVersion 7→8**；`kimi wa` / `kimi ha` 均命中「きみは」 |
| T1-3 韩文罗马字 | 新增 `Korean.cs`（`Initials` 19 / `Vowels` 21 / `Finals` 28 + 兼容区 Jamo U+3131..U+3163），按 `AC00 + L*21*28 + V*28 + T` 分解初 / 中 / 终声 → 国语院 RR 逐字转写；`Japanese.ReadingBigrams` 的读音列 gate 扩到谚文段，写入 `reading_meta_tok` | **AnalyzerVersion 8→9**；只做字面转写，连音 / 鼻化留后置迭代 |
| T1-4 跨语言命中分层 | 读音兜底趟新增 `ReadingRanker` 后置分档：`search_docs` v6 增 `reading_tok`（读音 bigram 原文副本，contentless FTS 回读不到 token 文本），候选回读后按「**整词前缀 3 > 整词包含 2 > 其它 0**」重排，档内按 bm25；cross-lingual 趟沿用列权重（title 4.0 > artist 3.0 > … > lyrics 1.5） | **Schema 5→6** 触发重建（AnalyzerVersion 不变）；分档只对 ≤ limit 候选做一次 `IN` 查询 + 字符串比较；计划中的「散 bigram 高 / 低覆盖」两档不可达（读音表达式要求全部 bigram 连续出现） |
| T1-5 accent folding | 新增 `data/accent_fold.tsv`（488 条，NFD 派生的「预组合拉丁字母 → ASCII 基字母」），在 `Analyzer.Normalize` 的 NFKC 之后应用并丢弃组合音标码点；索引 / 查询共用同一函数；表由**纯 .NET** `tools/gen_tables` 产出 | **AnalyzerVersion 9→10**；`Beyoncé → beyonce`；ł/ø/đ 等无规范分解字母保持原样（已知限制） |
| T1-6 拼音音节级模糊 | `SearchQuery.CompilePinyinLoose` 对每个**有效拼音音节**（`PinyinSegmenter.IsSyllable` 门控，英文词不扩展）按声母 `zh/z、ch/c、sh/s、n/l、f/h`、韵母 `ang/an、eng/en、ing/in` **双向**展开（每音节 ≤4），同音节 `OR`、音节间 `AND` | 只在兜底趟，主路径零成本、**不递增 AnalyzerVersion**；`周伦` → `(zhou OR zou) AND (lun* OR nun*)` |
| T1-7 日文新字体归一 | 实测确认 ToolGood 繁简词库**不覆盖**日文新字体（`鉄/絵/円/広/変/楽/駅` 原样保留，旧字体 `鐵/繪/圓/廣/變/樂/驛` 能转简）；新增 `data/variant_fold.tsv`（3170 条）：Unihan `kSimplifiedVariant` 取繁→简，新字体经 `kJapaneseOldVariant` 串联旧字体再取简体（`鉄→鐵→铁`），**只保留 ToolGood 未覆盖的字符**，在 `Analyzer.Normalize` 中于 ToolGood 之前应用 | **AnalyzerVersion 10→11**；搜「银河铁道」主趟命中「銀河鉄道の夜」而不触发兜底 |
| T1-8 模糊层词典化 | 不落盘 SymSpell 删除词典，直接用**索引真实词表**：`FtsStore.LoadFuzzyVocabulary()` 懒加载 `DISTINCT term`（只留 ASCII 词，按写入纪元 `_writeEpoch` 缓存失效），`FuzzyVocabulary.PrefixRange` 二分取前缀区间，`MyersWithinOne`（位并行 Levenshtein ≤1，>64 字符退回有界 DP）叠加相邻换位精筛；词表只扫文本列，某词元在词表无候选时**退回无词表的变体枚举**（回归 `SearchLayerTests.FuzzyVocabularyRecall`） | 词表不落盘、不改 schema、不递增 AnalyzerVersion；加载失败自动退回旧「500 变体枚举」；3000 曲 qbench `latin_typo` 5.31→5.05 ms、`latin_swap` 5.26→5.08 ms |
| T2-8 Unihan 释义调优 | 单英文词候选上限沿用生成表侧 `EN2HANZI_MAX = 8`；查询侧总预算 `Analyzer.CrossLingualBudget = 32`（实测单词查询永不触及，3 词查询仍在预算内，仅 ≥4 个英文词才截断）；修掉 `kDefinition` 解析噪音（旧正则把 `13th lunar mansion` 切成 `th`，`th` 曾覆盖 10.7% 文档），重生成 `def_en2hanzi.tsv` / `def_hanzi2en.tsv`（48 个汉字受影响） | 两张表仅查询侧使用，**不递增 AnalyzerVersion**、无需重建；B=8 与 B=32 延迟无差异 |
| T2-9 歌词罗马音生成 | `IndexerOptions.RomajiLyrics`（FFI `romaji_lyrics`、CLI `--romaji-lyrics`、设置「生成歌词罗马音索引」，**默认 false**）开启后对**无 LRC 音译层**且含假名的歌词复用 `lyrics.Readings` 填入 `lyrics_rom_tok`；有用户音译时不覆盖；`SearchQuery.ReadingColumns` 扩为 `reading_meta_tok lyrics_rom_tok` | `StoreMeta.RomajiLyrics` + meta 键 `romaji_lyrics`，切换即全量重建；schema 仍 v7（只增 meta 键）；开启后索引约 2×（真实 165 首 2.42 → 4.53 MB） |

**范围外**：西里尔 / 希腊 / 阿拉伯 / 天城文等其它文字的拉丁转写——机制与 T1-3 同型（Unicode 数据
派生映射表），但转写标准正确性验证成本高，等真实曲库需求出现再立项。

## 3. 灰度门槛（每项进入实施清单的条件）

1. 黄金向量全绿（新增样例先行入表，规则改动先改向量再改实现）；
2. qbench P95 不高于基线 +10%，索引体积增幅记录在案；
3. 标注查询集召回@k / MRR 有可量化提升——用 `qbench eval`（`bench/qbench/QueryEval.cs.txt`）在同
   一语料上对比改动前后：**窄查询看 R@50、宽查询看 P@10 / NDCG@10**；
4. `AnalyzerVersion` 递增次数**攒批合并**，避免用户侧反复全量重建。

## 4. 其它已落地事实与未落地项

- **曲库语言画像**：`search_meta` 记 `has_japanese` / `has_korean` / `has_han` / `has_latin` 四位
  （schema v7），构建收尾从索引内容列（标题 / 歌手 / 专辑 / 文件名 / 歌词 / 译文 / 音译）的字符脚本
  统计得出，不含派生的拼音 / 首字母 / 读音列；增量承接旧画像做 OR。查询侧无日 / 韩内容时永久跳过
  读音兜底趟，跨语言趟按候选脚本定向裁剪（实现见 `IndexerEngine.ScriptProfile`、
  `SearchSession.FilterCrossLingual`，测试 `SearchLayerTests.LanguageProfile`）。
- **查询结果 LRU**：`SearchSession` 实例内按「查询串（trim + 小写）+ scope + limit / offset / fuzzy /
  minExact / candidateCap + AnalyzerVersion」做 **128 条 LRU**；单条结果 > 500 条不入缓存；随会话
  一起丢弃（`SearchSession.CloseCached`），无需额外失效逻辑。
- **T4 已落地项**：T4.1 策展跨语言专名表 `data/lexicon_cross.tsv`（**CC0-1.0**、自建 seed，由
  `tools/gen_tables` 编译进 `EmbeddedResource`）；T4.2 LRC 分层置信度写 DocStore **v4** 的
  `layer_conf` 列；T4.3 数据包 manifest / `data_pack_id` / 能力降级（缺表时按能力裁剪而非报错）。
- **零大运行时约束**：运行时不依赖 Python；索引器为 .NET NativeAOT，数据表以 `EmbeddedResource`
  编入程序集，拼音 / 繁简由 ToolGood.Words（NuGet，静态编入）提供；构建期表生成统一走纯 .NET
  `tools/gen_tables`（覆盖 `nfkc` / `accent_fold` / `variant_fold` / `ja_readings` / `def_en2hanzi` /
  `def_hanzi2en` 六张表），`build.sh` 无 python3 分支。迁移期逐字节比对 5 张既有表数据行完全相同，
  `nfkc.tsv` 因 Unicode 版本差多一条 `U+A7F1 → S`，故按「表变即重建」把 AnalyzerVersion 11→12。
- **未落地**：**T2-7 助词容错矩阵**（需真实查询日志确认 は/へ/を 双写是否足够）——日志闭环已补齐：
  `services/search/query_log.dart`（过滤边打边搜的单拉丁字符中间态、保留 `wa`/`ha`/`wo`）+
  `query_log_file.dart`（JSONL，512 KiB 上限、超限轮转 `.1`、IO 失败静默）+ `SearchService.search`
  记录点 + 设置页「清除查询日志」；与日志开关同一开关，关闭即零成本 no-op，内容仅查询串 / 命中数 /
  兜底趟 / 耗时 / scope。下一步：等真实使用积累后按 `query` 聚合比对 `wa` / `ha` 两种输入的命中数，
  若 `ha` 显著偏少则在读音列补全助词变体，矩阵成型后回填。
