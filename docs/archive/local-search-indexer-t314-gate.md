# EraStore S3 实测：T3.10 / T3.13 / T3.14 / T3.15

> 日期：2026-11-24（第二轮），末轮 2026-11-27。代码：`main` 工作区（EraStore 增量 + 只读 mmap +
> 生产路径去 FTS）。逐轮代码清单见 [`local-search-indexer-rounds.md`](local-search-indexer-rounds.md)。
>
> **结论先行**：T3.10（增量 + 墓碑 + 分层合并）已落地；T3.13 生产查询路径零 v7 / FTS5；T3.15
> 切换逻辑 Linux 可复现、Windows / macOS 待真机；**T3.14 七项门禁 7/7 通过**（30k，空闲机器：
> p50 7.7–9.6 ms、p95 28.5–32.3 ms、匿名 RSS 56.5–58.7 MB）。

环境与语料：Linux 7.3.5-zen1 x86_64 / i9-13980HX / ≈29.7 GiB / .NET 10.0.114（NativeAOT 另测）；
语料 `bench/gen_corpus.py`，seed `20261013`，2–8 KB 中文歌词 / 曲，50% `.lrc`，档位 5,000 / 30,000 /
48,700 曲；查询集 `bench/qbench` 固定 14 条。

## 1. 全量构建与存储（最终：S4 / DocStore v4）

| 指标 | 30k 实测 | 对照（首轮 v13 / S0 基线） |
|---|---|---|
| `liveBytes` = `fileBytes`（收尾压缩后） | **136.6 MB**（5k 22.7 MB） | v13 229.0 MB |
| `bytes_per_track` | **4.45 KiB** | S0 12.75 KiB（0.35×） |
| 构建本体 / 收尾自动压缩 | 29.1 s → 30.7 s（+5.6%，10% 内）；221 → 1 段 | S0 109.1 s；v13 286 段 |
| `rss_peak_build`（NativeAOT） | **142.0 MB** | 181 MB（0.78×） |

收益全部来自「歌词字面列不建首尾 unigram」（T3.4 默认关）；真实库 ≥20% 去重率需真实 `library.db`
抽样验证。段数由 `MaxSegmentBytes = 4 MB`（估算）决定，真实歌词下单段约 4k 曲，段越大 RSS 越高、
段越小查询越慢。

## 2. 查询（`bench/qbench` 走 `SearchSession.Run`，`Cache=false`）

| 指标 | 基线（§8.0） | 目标 | 实测（30k，已压缩到 8 段） |
|---|---|---|---|
| `query_p50` | 30.2 ms | ≤10.57 ms | **7.7–9.6 ms**（v14 复测 7.31–7.36） |
| `query_p95` | 69.7 ms | ≤34.85 ms | **28.5–32.3 ms**（v14 复测 29.6–32.2） |

- 测量条件：机器空闲；有 1–2 个活跃 CPU 进程时 p50 漂到 10.6–12.2 ms、p95 33–36 ms。提速机制：
  bitset 候选评估（每 atom 段内文档位图 + 布尔树位运算，df = popcount）、单词 atom 预计算加权 tf、
  固定 top-k（上限 `limit + offset`，堆走 `ArrayPool<ScoredHit>`），叠加 df 缓存、`OrIter` 堆化。
- 分档：5k 4.8–6.2 / 35.5–36.3 ms；48.7k 未压缩 465 段 46.7 / 225.2 ms，`compact` 10 轮后
  13.6–15.0 / 43.7–45.0 ms。存储层引擎级基准 pooled P50/P95 0.017 / 0.259 ms、open 3.94 ms ——
  不达标的是查询计划 + 逐条 bm25 的托管开销。
- 查询期匿名 RSS（`smaps_rollup` 的 `Anonymous:`，含 ≈4–5 MB Python `ctypes` 宿主）：基线
  4.0–5.4 MB、open 后 6.9–8.4 MB、首条 CJK 查询后 **56.5 MB**、Latin 查询后 57.9–58.6 MB、宽查询
  57.2–57.3 MB —— 全部 ≤60 MB，与索引体积基本无关。归因：首次 `GetPinyin` +92.9 MB（ToolGood.Words
  3.1.0.3）。措施：`MemoryTrim.cs` 惰性加载后置位 + `GCCollectionMode.Aggressive` 回收（首查
  ≈8 ms）+ 每 16 条查询兜底；`SearchApiJson` 的 `sink` 直写（P50 46.3 → 42.1 ms）。

## 3. §8.0 七项门禁（30k，空闲机器）

| # | 指标 | 基线 | 目标 | 实测 | 判定 |
|---|---|---|---|---|---|
| 1 | `bytes_per_track` | 12.75 KB | ≤10.2 KB | **4.45 KB（0.35×）** | ✅ |
| 2 | `open_ms` | 未单独统计 | ≤10 ms | 3.94 ms | ✅ |
| 3 | `first_query_ms` | ≈1.1 s | ≤100 ms | 1.39 ms | ✅ |
| 4 | `query_p50` | 30.2 ms | ≤10.57 ms | 7.3–9.6 ms | ✅ |
| 5 | `query_p95` | 69.7 ms | ≤34.85 ms | 28.5–32.3 ms | ✅ |
| 6 | `rss_peak_build` | 181 MB | ≤144.8 MB | 142.0 MB（NativeAOT） | ✅ |
| 7 | `rss_query` | 未单独统计 | ≤60 MB（匿名） | 56.5–58.7 MB | ✅ |

**判定：7/7 通过。** 有并发负载时延迟会抖到目标边缘。按 §5.4.4 可进入 S3 合并评审，合并前仍需
T3.15 的 Windows / macOS 实机验证与全平台 CI。门禁之外：全量收尾自动 `compact` 已实现；O8 位打包 /
postings 紧凑化（第十、十二轮已落地）可进一步压低固定成本与 NativeAOT RSS。

## 4. T3.10 / T3.13 / T3.15 结论

- **T3.10 增量**：首脏曲（稳态 8 段）应用 72 ms / 合并 0 ms / 总 1.3 s；100 首脏曲 147 ms / 2.7 s
  / 5.3 s；全量对照 40.5 s。应用阶段只与脏曲数相关；合并是唯一 O(库) 部分（2 s 预算 / 4k 源 doc
  限界），465 → 13 段共 6 轮 `compact`。**合并策略校准**：设计稿「段数 ≥8」在真实歌词下每次增量
  要重写一个 ~4k 曲段（1.2–1.4 s），改为「段数 ≥24 + 只归并小段」。
- **T3.13 边界**：生产查询路径零 FTS —— `era_search_open` / `health` 只读 `search.era/CURRENT` +
  Manifest（`metaVersion` 过旧返回 3），`era_search_run` 走 `SearchSession → EraQueryPlan`，
  `fallback` / `decorate` 只读 `library.db`。`FtsStore.cs` 整体删除（T3.13b），`--legacy-fts` /
  `--merge-every` / `merge_every_updates` 一并删除（ABI 与 JSON 字段名不变）。查询 IR 的
  `{title_tok ...} : "..."` 语法现在是 `EraStore/Expression.cs` 的**内部语法**，不是 FTS5。
- **T3.15 切换**：Linux 自动测试全通过（重建 + `CURRENT` 原子切换、句柄占用致删除失败只告警、
  未引用旧世代重试清理、槽前 / 槽后注入中断、增量提交前异常不改旧世代）；Windows / macOS 待真机
  （判定：删除失败不得让 `build` 返回非 0 或 `CURRENT` 回退；清理后不得残留未引用文件）。

## 5. 交付与后续

- **第十一轮（2026-11-26，Q2–Q5 / Q8 / S3 / S6 / S7 / E5）**：C# **PASS 4273**、Flutter
  **1225 passed / 42 skipped**、`dart analyze` 0；5k `fileBytes 25,603,565`（**5.00 KiB/曲**，
  含 S6 +8 B/曲）、positions 16,207,455、1 段、`verify ok`；eval `981bcfaa…` 逐项与基线相同
  （P@1 .973 / NDCG@10 .9778）；延迟 p50 **1.10–1.11 ms** / p95 **19.3–20.0 ms**；唯一默认行为
  变化是 Q4（同日「窗口 ABI v11」复核：PASS 4273 / FAIL 0 / KNOWN-GAP 0 / BLOCKED 3）。
- **第十二轮（2026-11-27，O11/O12）**：O11 doc 序列位打包（flags `0x02 = docs_packed`）+ O12 tf
  位图裁剪（`0x04 = trimmed_bitmap`）；5k `fileBytes` 25,563,565 → **25,441,844**，Postings
  4,950,439 → **4,828,719**（−2.46%）；37 题逐字段相等；新 reader 可读旧格式，旧二进制拒绝新索引
  （`倒排块 flags 非法`），`index_format` 仍为 1。

**下一步**：① Windows / macOS 实机跑 §4 的占用 / 中断场景（E1）；② T4.1 词表人工复核（≥10% 抽样
+ 第二名评审签字，当前标 `seed`）；③ N10 / N11 仍 BLOCKED（per-track 语言画像 / 单字歌词召回语义），
N18（df 预算）已落地但默认关闭、阈值需真实库回放；④ `bench/REPORT.md` 长基准重跑（需
`ALLOW_LONG_BENCH=1`）；⑤ Q4 用真实查询日志跑 replay，Q3 / Q8 用真实库分布校准；⑥ S4 / S5 与
⑦ 跨语言 T2-7 均需真机与真实数据回填（`query_log` / `query_log_file` 已就位）。

## 6. 可改进项（非门禁）

> **默认生效边界**：默认路径只有 Q2 / Q5 / S3 / S6 / S7 / E5，以及 Q4（仅 `default@1` /
> `fast@1`，属行为变化）。**Q3 / Q8 只交付机制 / 旋钮：默认值不变、且未接入任何运行配置**。
> S2 的 `PinyinLyrics` 免位置已测量并**明确不采纳**（5k P@1 0.973 → 0.838）。

已交付：**Q1** DocStore v5 `lyrics_digest`（歌词整行相等；前缀 / 包含仍 `none`，+0.68 KiB/曲）；
**Q2** 邻近度扩到歌词原文 / 译文 / 音译 / Mixed / Reading / Fuzzy，候选 ≤ cap 才读位置块（5k
p50 1.80→1.77 ms、p95 13.35→11.33 ms）；**Q3** `MinPinyinPrefixTokenLength` 默认 **3**（3 字符
完整音节加前缀会扩到另一个音节，**5k 合成库实测 df 约翻倍**；N=4 时 `pinyin_initials` found@50
4→3 召回降）；**Q4** `RequireStrongKindForShortCircuit` 只有 `Partial` 时继续跑拼音 / 丢词 / 读音
（5k eval 逐题不变；400 曲 64 题 A/B：25 题结果集变化、5 处名次、1 题 top-1 互换）；**Q5** `includePrefix`
按方案派生，`minimal@1` 无任何 `*`；**Q8** `TermDf / AtomDf / EstimateDf` +
`df_budget` 跳过（默认 0）；**S1** 收尾压缩 `MergeToNewGeneration` 后跳过 defrag；**S2** 音译层
默认免位置 + O8 位置块位打包（5k 26.27→25.56 MB；`PinyinLyrics` / `PinyinMeta` / 歌词首字母免位置
**不采纳**）；**S3** `TermCodec` 超长词 → `0x01+MD5`（33B）；**S6** DocStore v6 `meta_hash`
（title / artists / album 原始值，FNV-1a 64，`metaVersion 5` 全量重建，+8 B/曲）；**S7** 无脏曲也
`Maintain`（死行 ≥20% 或段 ≥24）；**S8** O11 `0x02` + O12 `0x04`；**E5** 设置页诊断行；**E6**
`StoreReader.Dispose` 显式关流 + 构建前后 compacting GC + 会话释放断开模糊词表 / 段缓存 / LRU。

| # | 状态 | 要点 |
|---|---|---|
| Q6 / Q7 | ❌ 未开始（产品） | Q6 per-track 语言画像（N10：纯汉字日文标题按中文拼音，需新 DocStore 列 + 重建 + 真实日文库）；Q7 单字 CJK 歌词召回（N11，`RequireMetadataForSingleChar`，回归面大） |
| S4 / S5 | ❌ 未开始 | S4 段大小固定 4 MB，自适应需真机 / 真实曲库多档；S5 LRC 分层仍按同时间戳行号猜，需真实多语 LRC 样本 |
| E1 / E2 | ❌ 未开始 | E1 T3.15 四场景（句柄占用 / 重建 / 删除重试 / 构建中断，需真机）；E2 T4.1 词表 ≥10% 抽样 + 第二人签字（当前 `seed`） |
| E3 / E4 | ❌ / ◐ | E3 `bench/REPORT.md` 长基准重跑（`ALLOW_LONG_BENCH=1`），`run_bench.py` 仍 v7 措辞；E4 `SearchApi.Busy` 预留 |

