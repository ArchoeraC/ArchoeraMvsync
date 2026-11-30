// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using Archoera.Indexer.EraStore;
using Archoera.Indexer.EraStore.Iterators;

namespace Archoera.Indexer.Tests;

internal static partial class EraStoreBitsetEquivalenceTests
{
    /* ------------------------------------------------------------------ */
    /* 断言工具                                                            */
    /* ------------------------------------------------------------------ */

    private static void CheckSameSequence(
        string label, List<EraCandidate> actual, List<EraCandidate> expected)
    {
        var ok = actual.Count == expected.Count;
        var detail = $"{actual.Count}/{expected.Count}";
        if (ok)
        {
            for (var i = 0; i < actual.Count; i++)
            {
                if (actual[i].TrackIdHex != expected[i].TrackIdHex)
                {
                    ok = false;
                    detail = $"#{i} track {actual[i].TrackIdHex}/{expected[i].TrackIdHex}";
                    break;
                }
                if (!Close(actual[i].Score, expected[i].Score))
                {
                    ok = false;
                    detail = $"#{i} score {actual[i].Score:R}/{expected[i].Score:R}";
                    break;
                }
            }
        }
        Program.Check(label, ok, detail);
    }

    /// <summary>只比召回集合（忽略分数）：用于「降级召回 = AND」这类分数必然不同的断言。</summary>
    private static void CheckSameTrackSet(
        string label, List<EraCandidate> actual, List<EraCandidate> expected)
    {
        var actualTracks = new HashSet<string>(
            actual.Select(c => c.TrackIdHex), StringComparer.Ordinal);
        var expectedTracks = new HashSet<string>(
            expected.Select(c => c.TrackIdHex), StringComparer.Ordinal);
        Program.Check(label, actualTracks.SetEquals(expectedTracks),
            string.Join(',', actualTracks));
    }

    private static void CheckSameScoreSet(
        string label, List<EraCandidate> actual, List<EraCandidate> expected)
    {        var actualByTrack = new Dictionary<string, double>(StringComparer.Ordinal);
        foreach (var candidate in actual) actualByTrack[candidate.TrackIdHex] = candidate.Score;
        var expectedByTrack = new Dictionary<string, double>(StringComparer.Ordinal);
        foreach (var candidate in expected) expectedByTrack[candidate.TrackIdHex] = candidate.Score;

        var ok = actualByTrack.Count == expectedByTrack.Count;
        var detail = $"{actualByTrack.Count}/{expectedByTrack.Count}";
        if (ok)
        {
            foreach (var (track, score) in expectedByTrack)
            {
                if (!actualByTrack.TryGetValue(track, out var hit))
                {
                    ok = false;
                    detail = $"missing {track}";
                    break;
                }
                if (!Close(hit, score))
                {
                    ok = false;
                    detail = $"{track} {hit:R}/{score:R}";
                    break;
                }
            }
        }
        Program.Check(label, ok, detail);
    }

    private static bool Close(double a, double b)
    {
        var scale = Math.Max(1.0, Math.Max(Math.Abs(a), Math.Abs(b)));
        return Math.Abs(a - b) <= 1e-9 * scale;
    }

    private static bool SameSequence(IEnumerable<string> actual, IReadOnlyList<string> expected)
    {
        var i = 0;
        foreach (var item in actual)
        {
            if (i >= expected.Count || item != expected[i]) return false;
            i++;
        }
        return i == expected.Count;
    }

    private static bool ContainsTrack(List<EraCandidate> candidates, string trackHex) =>
        candidates.Any(c => c.TrackIdHex == trackHex);

    private static double? ScoreOf(List<EraCandidate> candidates, string trackHex)
    {
        foreach (var candidate in candidates)
            if (candidate.TrackIdHex == trackHex) return candidate.Score;
        return null;
    }

    /* ------------------------------------------------------------------ */
    /* 语料                                                                */
    /* ------------------------------------------------------------------ */

    /// <summary>
    /// 24 条确定性语料：覆盖多字段同词、重复词频、6 个 moon* 词条、相邻 / 不相邻 / 逆序 /
    /// 重复词短语、末词前缀、title/artist 交叉作用域。所有 doc 都是活行。
    /// </summary>
    private static List<AnalyzedDoc> Corpus()
    {
        var titles = new[]
        {
            new[] { "alpha", "beta" },
            new[] { "alpha", "alpha", "gamma" },
            new[] { "beta", "gamma" },
            new[] { "alpha", "night", "sky" },
            new[] { "night", "glow", "sky" },
            new[] { "rain", "falls", "down" },
            new[] { "rain", "down", "falls" },
            new[] { "echo", "echo" },
            new[] { "echo", "alpha", "echo" },
            new[] { "moonstone", "beta" },
            new[] { "moonlight", "gamma" },
            new[] { "moonshine", "alpha" },
            new[] { "moonbeam" },
            new[] { "moonrise", "beta" },
            new[] { "night", "star" },
            new[] { "night", "stone" },
            new[] { "alpha", "alpha", "alpha" },
            new[] { "gamma", "delta" },
            new[] { "moon", "alpha" },
            new[] { "delta", "echo" },
            new[] { "alpha", "moonstone" },
            new[] { "beta", "gamma", "alpha" },
            new[] { "night", "sky", "sky" },
            new[] { "rain", "falls", "down", "quiet" },
        };

        var artists = new[]
        {
            new[] { "alpha" }, new[] { "beta", "alpha" }, new[] { "alpha", "gamma" },
            new[] { "moonlight" }, new[] { "night", "sky", "moonlight" }, new[] { "gamma" },
            new[] { "alpha", "beta" }, new[] { "beta" }, new[] { "moonstone", "alpha" },
            new[] { "alpha", "beta" }, new[] { "alpha" }, new[] { "beta" },
            new[] { "alpha" }, new[] { "gamma" }, new[] { "alpha", "moonlight" },
            new[] { "beta" }, new[] { "alpha" }, new[] { "alpha", "gamma" },
            new[] { "gamma" }, new[] { "delta" }, new[] { "moonbeam" },
            Array.Empty<string>(), new[] { "alpha" }, new[] { "beta", "alpha" },
        };

        var lyrics = new[]
        {
            new[] { "gamma", "delta" }, new[] { "alpha", "gamma" }, new[] { "beta" },
            new[] { "rain", "falls", "down" }, new[] { "night", "sky" },
            new[] { "alpha", "alpha" }, new[] { "gamma" }, new[] { "alpha" },
            new[] { "beta", "beta" }, new[] { "gamma", "delta" },
            new[] { "alpha", "alpha", "alpha" }, new[] { "beta" }, new[] { "gamma" },
            new[] { "alpha" }, new[] { "beta", "beta" }, new[] { "alpha", "beta" },
            new[] { "gamma", "gamma" }, new[] { "alpha" }, new[] { "beta" },
            new[] { "echo", "echo" }, new[] { "gamma" }, new[] { "alpha", "beta" },
            new[] { "sky" }, new[] { "rain", "down" },
        };

        var docs = new List<AnalyzedDoc>(titles.Length);
        for (var i = 0; i < titles.Length; i++)
        {
            var tokens = new Dictionary<FieldId, string[]>
            {
                [FieldId.Title] = titles[i],
                [FieldId.Artist] = artists[i],
                [FieldId.Lyrics] = lyrics[i],
            };
            if (i == 0) tokens[FieldId.Album] = new[] { "alpha" };
            if (i == 4) tokens[FieldId.Album] = new[] { "night", "sky" };
            if (i == 5 || i == 6 || i == 20) tokens[FieldId.Filename] = new[] { "alpha" };
            docs.Add(SimpleDoc(i, tokens));
        }
        return docs;
    }

    private static AnalyzedDoc SimpleDoc(
        int index, params (FieldId Field, string[] Tokens)[] fields)
    {
        var tokens = new Dictionary<FieldId, string[]>();
        foreach (var (field, values) in fields) tokens[field] = values;
        return SimpleDoc(index, tokens);
    }

    private static AnalyzedDoc SimpleDoc(int index, IReadOnlyDictionary<FieldId, string[]> tokens) =>
        new(TrackBytes(index), RevBytes(index), (ushort)(index & 0x7), (byte)(index & 0x03), tokens,
            Text(tokens, FieldId.Title), Text(tokens, FieldId.Artist), Text(tokens, FieldId.Album));

    private static string Text(IReadOnlyDictionary<FieldId, string[]> tokens, FieldId field) =>
        tokens.TryGetValue(field, out var raw) ? string.Join(' ', raw) : string.Empty;

    private static bool HasField(
        AnalyzedDoc doc, FieldId field, string term, bool prefix)
    {
        if (!doc.Tokens.TryGetValue(field, out var tokens)) return false;
        foreach (var token in tokens)
        {
            if (prefix
                    ? token.StartsWith(term, StringComparison.Ordinal)
                    : string.Equals(token, term, StringComparison.Ordinal))
                return true;
        }
        return false;
    }

    private static int CountField(
        AnalyzedDoc doc, FieldId field, string term, bool prefix)
    {
        if (!doc.Tokens.TryGetValue(field, out var tokens)) return 0;
        var count = 0;
        foreach (var token in tokens)
        {
            if (prefix
                    ? token.StartsWith(term, StringComparison.Ordinal)
                    : string.Equals(token, term, StringComparison.Ordinal))
                count++;
        }
        return count;
    }

    private static byte[] TrackBytes(int index)
    {
        var track = new byte[16];
        // 前 4B 小端存 index：测试语料最多 16k+ 条，旧 pattern 每 256 条会撞尾字节。
        System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(track, index);
        for (var i = 4; i < 16; i++) track[i] = (byte)(index * 13 + i);
        return track;
    }

    private static byte[] RevBytes(int index)
    {
        var rev = new byte[16];
        for (var i = 0; i < 16; i++) rev[i] = (byte)(index * 29 + i * 3);
        return rev;
    }

    private static string Track(AnalyzedDoc doc) => Convert.ToHexString(doc.Track).ToLowerInvariant();

    private static BuildOptions Options(int docsPerSegment, HashSet<FieldId>? noPositions = null) => new()
    {
        DocsPerSegment = docsPerSegment,
        Gen = 1,
        FileUuid = Enumerable.Range(0, 16).Select(i => (byte)(0x80 + i)).ToArray(),
        CreatedMs = 1_760_000_000_000,
        NormalizerVersion = 1,
        TokenizerVersion = 2,
        NoPositionFields = noPositions ?? new HashSet<FieldId>(),
    };

    private static string NewDir()
    {
        var dir = Path.Combine(Path.GetTempPath(), "archoera-bitset-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        return dir;
    }

    private static void Cleanup(string dir)
    {
        try
        {
            Directory.Delete(dir, recursive: true);
        }
        catch (IOException)
        {
            // 临时目录清理失败不影响测试结论。
        }
    }
}
