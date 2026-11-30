// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using Archoera.Indexer.EraStore.Iterators;

namespace Archoera.Indexer.EraStore;

internal static partial class EraQueryPlan
{
    /* ------------------------------------------------------------------ */
    /* bm25 支持：文档频率 / 词频 / 行长度                                  */
    /* ------------------------------------------------------------------ */

    /// <summary>
    /// 段内评分器：为每个 atom × field 预建倒排游标，候选 doc 按升序推进时直接
    /// <see cref="PostingsCursor.Advance"/>。旧实现对每个候选重新二分词典 / 扫前缀，
    /// 宽命中查询（hello ≈5k 行）会退化成 200ms 级；这里把查找成本压到每段一次。
    /// </summary>
    private sealed class SegmentScorer
    {
        private readonly SegmentReaders _seg;
        private readonly AtomPlan[] _plans;
        private readonly double[] _tf;
        private readonly double[] _idf;
        private readonly bool[] _computed;

        private readonly double[]?[]? _precomputedTf;

        public SegmentScorer(
            SegmentReaders seg, List<Atom> atoms, int[] dfs, uint n, double[]?[]? precomputedTf = null)
        {
            _precomputedTf = precomputedTf;
            _seg = seg;
            _plans = new AtomPlan[atoms.Count];
            _tf = new double[atoms.Count];
            _idf = new double[atoms.Count];
            for (var i = 0; i < atoms.Count; i++)
            {
                // 已有预计算 tf 的 atom（单词）不再建游标；词组才需要位置游标。
                if (precomputedTf is null || precomputedTf[i] is null)
                    _plans[i] = BuildPlan(seg, atoms[i]);
                // df / n 在一次 Execute 内是常量：逐 doc 调 Math.Log 是宽命中集的明显浪费。
                _idf[i] = EraBm25.Idf(dfs[i], n);
            }
            _computed = new bool[atoms.Count];
        }

        public double Score(
            int docId, List<Atom> atoms, ScoreNode scoreTree, double avgRowLen)
        {
            var lens = _seg.Docs.Lengths(docId);
            var rowLen = 0;
            foreach (var len in lens) rowLen += len;
            if (avgRowLen <= 0) return 0;

            // 逐 doc 复用预分配缓冲：宽命中（上万行）下不能每次 new 数组 / List。
            Array.Clear(_computed);
            double total = 0;
            AddContributions(scoreTree, docId, lens, rowLen, avgRowLen, ref total);
            return -total;
        }

        /// <summary>按需计算某 atom 在该 doc 的加权 tf（同一 doc 内只算一次）。</summary>
        private void EnsureTf(int index, int docId, ReadOnlySpan<ushort> lens)
        {
            if (_computed[index]) return;
            _computed[index] = true;
            if (_precomputedTf is { } pre && pre[index] is { } values)
            {
                _tf[index] = values[docId];
                return;
            }
            if (_idf[index] == 0) return;

            var plan = _plans[index];
            var weightedTf = 0.0;
            foreach (var field in plan.Fields)
            {
                // 该字段根本没有该词条（或该 doc 该字段为空）→ 不可能命中，免去游标推进。
                if (!field.HasCursors || lens[(int)field.Field - 1] == 0) continue;
                var tf = Tf(plan, field, docId);
                if (tf <= 0) continue;
                weightedTf += tf * EraBm25.Weights[(int)field.Field - 1];
            }
            _tf[index] = weightedTf;
        }

        /// <summary>节点在该 doc 是否有命中（AND 短路：第一个缺席的子节点之后不再算）。</summary>
        private bool Present(ScoreNode node, int docId, ReadOnlySpan<ushort> lens)
        {
            switch (node)
            {
                case ScoreLeaf leaf:
                    EnsureTf(leaf.AtomIndex, docId, lens);
                    return _tf[leaf.AtomIndex] > 0;
                case ScoreOr or:
                    foreach (var child in or.Children)
                        if (Present(child, docId, lens)) return true;
                    return false;
                case ScoreAnd and:
                    foreach (var child in and.Children)
                        if (!Present(child, docId, lens)) return false;
                    return true;
                default:
                    return false;
            }
        }

        /// <summary>
        /// 累加参与计分的叶子。AND 先做存在性判定：不满足的分支整支不计分，
        /// 且只算到第一个缺席子节点（宽命中集里大量文档只命中外层 OR 的另一支）。
        /// </summary>
        private void AddContributions(
            ScoreNode node, int docId, ReadOnlySpan<ushort> lens, int rowLen,
            double avgRowLen, ref double total)
        {
            switch (node)
            {
                case ScoreLeaf leaf:
                    EnsureTf(leaf.AtomIndex, docId, lens);
                    var tf = _tf[leaf.AtomIndex];
                    if (tf <= 0) return;
                    total += _idf[leaf.AtomIndex] * tf * (EraBm25.K1 + 1)
                        / (tf + EraBm25.K1 * (1 - EraBm25.B + EraBm25.B * rowLen / avgRowLen));
                    return;
                case ScoreOr or:
                    foreach (var child in or.Children)
                        AddContributions(child, docId, lens, rowLen, avgRowLen, ref total);
                    return;
                case ScoreAnd and:
                    foreach (var child in and.Children)
                        if (!Present(child, docId, lens)) return;
                    foreach (var child in and.Children)
                        AddContributions(child, docId, lens, rowLen, avgRowLen, ref total);
                    return;
            }
        }

        private sealed class AtomPlan
        {
            public Atom Atom = null!;
            public List<FieldPlan> Fields = new();
        }

        private sealed class FieldPlan
        {
            public FieldId Field;
            public List<TokenCursors> Tokens = new();

            /// <summary>该字段是否存在至少一个词条游标（否则打分时整列跳过）。</summary>
            public bool HasCursors;
        }

        private sealed class TokenCursors
        {
            public List<PostingsCursor> Cursors = new();

            /// <summary>游标较多时（前缀展开）改用按 doc 归并的 tf 游标，避免每 doc 线性扫全部展开。</summary>
            public MergedTf? Merged;
        }

        /// <summary>超过该游标数才启用归并（少量游标时线性扫更快）。</summary>
        private const int MergedTfThreshold = 4;

        /// <summary>
        /// 多个倒排游标的 tf 归并（前缀展开）：按 doc 升序维护小顶堆，查询某个 doc 时
        /// 只推进堆顶，把该 doc 上所有展开词条的 tf 求和。旧实现每 doc 线性扫全部
        /// 游标（1 万展开 × 3 万 doc），是宽前缀查询的主要热点。
        /// </summary>
        private sealed class MergedTf
        {
            private readonly List<PostingsCursor> _cursors;
            private readonly int[] _heap;
            private int _count;
            private bool _started;

            public MergedTf(List<PostingsCursor> cursors)
            {
                _cursors = cursors;
                _heap = new int[cursors.Count];
            }

            public int TfAt(int docId)
            {
                if (!_started)
                {
                    _started = true;
                    for (var i = 0; i < _cursors.Count; i++)
                    {
                        if (_cursors[i].Advance(0)) _heap[_count++] = i;
                    }
                    for (var i = (_count >> 1) - 1; i >= 0; i--) SiftDown(i);
                }

                while (_count > 0)
                {
                    var top = _heap[0];
                    if (_cursors[top].CurrentDoc >= docId) break;
                    if (_cursors[top].Advance(docId)) SiftDown(0);
                    else RemoveRoot();
                }

                var sum = 0;
                while (_count > 0 && _cursors[_heap[0]].CurrentDoc == docId)
                {
                    var index = RemoveRoot();
                    var cursor = _cursors[index];
                    sum += cursor.CurrentTf;
                    if (cursor.Next()) Push(index);
                }
                return sum;
            }

            private void Push(int index)
            {
                _heap[_count] = index;
                _count++;
                SiftUp(_count - 1);
            }

            private int RemoveRoot()
            {
                var root = _heap[0];
                _heap[0] = _heap[--_count];
                if (_count > 0) SiftDown(0);
                return root;
            }

            private void SiftUp(int at)
            {
                while (at > 0)
                {
                    var parent = (at - 1) >> 1;
                    if (Compare(_heap[parent], _heap[at]) <= 0) return;
                    (_heap[parent], _heap[at]) = (_heap[at], _heap[parent]);
                    at = parent;
                }
            }

            private void SiftDown(int at)
            {
                while (true)
                {
                    var left = (at << 1) + 1;
                    if (left >= _count) return;
                    var smallest = left;
                    var right = left + 1;
                    if (right < _count && Compare(_heap[right], _heap[left]) < 0) smallest = right;
                    if (Compare(_heap[at], _heap[smallest]) <= 0) return;
                    (_heap[at], _heap[smallest]) = (_heap[smallest], _heap[at]);
                    at = smallest;
                }
            }

            private int Compare(int a, int b)
            {
                var ca = _cursors[a].CurrentDoc;
                var cb = _cursors[b].CurrentDoc;
                return ca != cb ? ca.CompareTo(cb) : a.CompareTo(b);
            }
        }

        private static AtomPlan BuildPlan(SegmentReaders seg, Atom atom)
        {
            var plan = new AtomPlan { Atom = atom };
            foreach (var field in atom.Fields)
            {
                var fieldPlan = new FieldPlan { Field = field };
                for (var i = 0; i < atom.Tokens.Count; i++)
                {
                    var group = new TokenCursors();
                    var last = i == atom.Tokens.Count - 1;
                    if (last && atom.PrefixLast)
                    {
                        foreach (var info in seg.Dict.ScanPrefix(
                                     field, atom.Tokens[i], MaxPrefixExpansions))
                            group.Cursors.Add(seg.Postings.Open(info.PostOffset, info.Df));
                    }
                    else if (seg.Dict.TryFind(field, atom.Tokens[i], out var hit))
                    {
                        group.Cursors.Add(seg.Postings.Open(hit.PostOffset, hit.Df));
                    }
                    fieldPlan.Tokens.Add(group);
                }
                foreach (var group in fieldPlan.Tokens)
                {
                    if (group.Cursors.Count > MergedTfThreshold)
                        group.Merged = new MergedTf(group.Cursors);
                }
                fieldPlan.HasCursors = fieldPlan.Tokens.Any(t => t.Cursors.Count > 0);
                plan.Fields.Add(fieldPlan);
            }
            return plan;
        }

        /// <summary>与旧 <c>TfInField</c> 等价：单词求和、词组按位置连续性计数。</summary>
        private static int Tf(AtomPlan plan, FieldPlan field, int docId)
        {
            var atom = plan.Atom;
            if (field.Tokens.Count == 0) return 0;

            if (atom.Tokens.Count == 1)
            {
                var group = field.Tokens[0];
                if (group.Merged is { } merged) return merged.TfAt(docId);

                var sum = 0;
                foreach (var cursor in group.Cursors)
                {
                    if (cursor.Advance(docId) && cursor.CurrentDoc == docId)
                        sum += cursor.CurrentTf;
                }
                return sum;
            }

            // 词组：首 token 的每个位置向后找 start+i；全程不分配 List。
            var count = 0;
            foreach (var cursor in field.Tokens[0].Cursors)
            {
                if (!cursor.Advance(docId) || cursor.CurrentDoc != docId) continue;
                foreach (var start in cursor.CurrentPositions)
                {
                    var matched = true;
                    for (var i = 1; i < field.Tokens.Count; i++)
                    {
                        if (!HasPosition(field.Tokens[i], docId, start + i))
                        {
                            matched = false;
                            break;
                        }
                    }
                    if (matched) count++;
                }
            }
            return count;
        }

        private static bool HasPosition(TokenCursors group, int docId, int target)
        {
            foreach (var cursor in group.Cursors)
            {
                if (!cursor.Advance(docId) || cursor.CurrentDoc != docId) continue;
                if (cursor.CurrentPositions.Contains(target)) return true;
            }
            return false;
        }
    }
}
