# 索引器逐轮实测归档（2026-11-24 ～ 2026-11-27）

> 从 `local-search-indexer-t314-gate.md` 归档：第一轮–第十二轮的结论、关键数字与格式事实。
> 当前门禁与待办以 gate 文档为准，本文件只作历史证据，不再更新。

## 逐轮结论

| 轮次 | 主题 | 结论与关键数字 |
|---|---|---|
| 1–2 | EraStore 读路径 + T3.10 / T3.13 / T3.14 / T3.15 | 七项门禁 7/7；30k 体积 0.60×、p50 7.7–9.6 ms；C# PASS 3170 / Flutter 1229 |
| 3 | 位集等价回归 | `EraStoreBitsetEquivalenceTests`（339 项，以旧程序集迭代器为参考）；C# PASS 3586；`rss_query` 56.6–58.7 MB |
| 4 | 删 v7 / FTS5、收尾 compact、V6 歌词预处理（analyzer v14） | C# PASS 3644；30k live 220.05 → **136.6 MB（4.45 KiB/曲，0.35×）**；真实曲库（117 首）歌词行级去重率 **21.8%**；5k narrow 桶 P@1 0.333→0.667 |
| 5 | DocStore v3 归一列 + 字面精确度 / 邻近度进桶序 | 体积 +0.90%；30k eval 逐项不变；5k narrow P@1 0.333→0.667 / MRR 0.611→0.778 / NDCG 0.710→0.833 |
| 6 | S4：T4.2 LRC 分层置信度（DocStore v4 `layer_conf`）、T4.3 数据包 manifest / `data_pack_id`、T4.1 跨语言词表 | 30k 构建 33.5 s、`fileBytes` 136.6 MB；eval NDCG@10 **0.9827** / P@1 1.000；p50 7.78 / p95 31.9 ms；C# PASS 3978 |
| 7 | S1：全量收尾压缩直接写新世代（`MergeToNewGeneration`） | 省掉 defrag；只剩 `CURRENT` 一个文件；格式锚 / Manifest / 段号语义不变，既有索引可读；C# PASS 4011 |
| 8 | Q1：DocStore **v5** `lyrics_digest` 歌词整行相等 | +697 B/曲（约 0.68 KiB，相对 4.45 KiB/曲 +15.3%）；`Manifest.CurrentMetaVersion 3 → 4`，v1–v4 旧索引拒绝并需全量重建；C# PASS 4045 |
| 9 | S2：歌词音译层免位置（`PinyinLyrics` 保留位置） | 2k 双派生层免位置体积 −34.7% 但**不可发布**：5k P@1 0.973 → 0.838（拼音短语退化为 AND 假阳性）；最终 5k `fileBytes 26,266,248`；C# PASS 4078 |
| 10 | O8：位置块位打包（flags `0x02 = positions_packed`） | 5k 26,266,248 → **25,563,565**（−2.675%，Positions −4.16%），eval 逐字段相同；1 段；C# PASS 4118 |
| 11 | Q2–Q5 / Q8 / S3 / S6 / S7 / E5 | 5k `fileBytes 25,603,565`（5.00 KiB/曲）、positions 16,207,455；eval `981bcfaa…` 不变；p50 1.10–1.11 / p95 19.3–20.0 ms；C# PASS 4273、Flutter 1225 passed / 42 skipped |
| 复核 | 窗口 ABI v11（非索引器改动） | C# PASS 4273 / FAIL 0 / KNOWN-GAP 0 / BLOCKED 3；Flutter 1233 passed；5k 与 eval 逐项与第十一轮一致 |
| 12 | S8：O11 doc 位打包 + O12 tf 位图裁剪 | 5k `fileBytes` 25,563,565 → **25,441,844**（−0.476%），Postings −2.46%；37 题 eval 逐字段一致；C# PASS 4131（合并后 4292） |

## 机制与文件归属

- 增量：`EraStore/Incremental.cs`（追加段 + 墓碑 + 有界分层合并 + `SelectMergeSet`）；合并预算按
  2 s / 4k 源 doc 限界，触发条件校准为「段数 ≥24 + 只归并小段」、死行 ≥20% 立即回收。
- 读取：`EraStore/StoreReader.cs`（只读 mmap、墓碑过滤、`TryReadCommitGen`、`LoadTrackState`、
  按表达式缓存逐 atom df）；`EraStore/DocStore.cs` v2 增 `mtime / lrc_mtime / lrc_size`，
  v4 增 `layer_conf`，v5 增 `lyrics_digest`，v6 增 `meta_hash`（FNV-1a 64，`metaVersion 5`）。
- 合并：`EraStore/Merger.cs` 流式 k 路归并（不物化全段 `term → postings`）、保留 Manifest 查询
  元数据；`MergeToNewGeneration` 未参与合并的段原样复制（CRC 比对）、活 doc 重新编号、新文件双槽
  fsync 后才原子替换 `CURRENT`；`Merge`（增量合并）保持同文件追加。
- 查询：`EraStore/QueryEngine.cs` bitset 候选评估（每 atom 位图 + 布尔树位运算，df = popcount）、
  单词 atom 预计算加权 tf、固定 top-k（`ArrayPool<ScoredHit>`，截断时按
  `(Score, SegmentIndex, DocId)` 与「全排序取前 k」一致）；`Iterators/OrIter.cs` 的 `Advance` 只
  抬堆顶；`SearchRanker.cs` 候选首来源内联。
- 构建：`IndexerEngine.RunEraOnly` 生产路径不写 `search.db`、全量流式分块
  （`EraBuildChunkSize=200`，峰值 RSS 从近 1 GB 降到 150–175 MB）；`BuildCompactor` /
  `BuildCompaction` 收尾压缩（段数 ≥24 才触发、最多 2 轮、失败只记 warn）。
- 内存：`MemoryTrim.cs` 惰性词库加载后置位、响应 / 构建收尾各做一次压缩回收，配合
  `SearchApiJson` 的 `sink` 直写与 `SetUtf8(ReadOnlySpan<byte>)`，首查匿名 RSS 从 ≈105 MB 降到
  ≈59 MB；E6 修复 `StoreReader` 句柄泄漏（`StoreReader.Dispose` 显式关流 + compacting GC）。
- Dart：`lib/services/search/search_index.dart` 的 `isAvailable` 只看 `search.era/CURRENT`，
  `SearchService._needsFullBuild` 同步调整，不再用 SQLite `search_meta` 探针。

## 格式事实

- **v5 `lyrics_digest`**：段体最后一列 `u32 offsets[N+1] + u64×M`；每 doc 一份严格递增去重的 64 位
  行哈希（行先走 `Analyzer.NormalizeMetadata`，去 ASCII 空格后按 UTF-8 做 FNV-1a 64）；空 doc 相邻
  偏移相同；读侧校验末偏移 = blob 长度、blob 长度 % 8 == 0、逐 doc 偏移递增。只覆盖原文 / 译文 /
  **显式**音译三层中实际参与索引的行；`Merger` 原样拷贝不重新归一。前缀 / 包含仍 `None`。
- **O8 位置块**：flags `0x01 = has_positions`、`0x02 = positions_packed`；每块取 varint 块体
  （`doc_delta | pos_count | Δpos...`）与位打包块体（`doc_delta | pos_count | width u8 | Σ Δpos`,
  LSB-first）中较小者，相等保留 varint；`width` 为该 doc 最大 Δpos 位宽（0..31）；位置块 12B 块头 /
  CRC / `pos_off` 语义不变；`index_format` 保持 **1**。整段无 Positions section 时读侧当作空。
- **O11 / O12 倒排块**：flags `0x02 = docs_packed`（doc Δ 位打包，取较小者，是 PForDelta 的退化形式：
  不设例外帧，离群 Δ 抬高 width 时整块回落 varint）、`0x04 = trimmed_bitmap`（tf 位图按
  `ceil(doc_count/8)` 截断，尾部未用位须为 0）。新 reader 可读旧格式，旧 reader 在未知 flags 位
  报 `倒排块 flags 非法` / `位置块 flags 非法`。
- **混合段合并**：同一词条可能同时来自「旧段（带位置）」与「新增量段（免位置）」，`MergeTerms`
  逐词条归一——只要任一条目无位置就把该词条所有条目降为无位置；全有 / 全无两种输入保持原行为。
  免位置属物理布局偏好、不升 `index_format`，因此**不需要重建**（新构建 / 新增量段按
  `EraStore.BuildDefaults` 写入）。
