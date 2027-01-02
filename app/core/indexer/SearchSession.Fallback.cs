// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

namespace Archoera.Indexer;

internal sealed partial class SearchSession
{
    /// <summary>
    /// 探测每个查询词在 title / artist 列的命中数，用于判断「哪个词是歌名」。
    /// 只在主趟不足的多词查询上执行，每词两次计数查询。
    /// </summary>
    private (List<int> Title, List<int> Artist) ProbeFieldAffinity(string query, int wordCount)
    {
        var title = new List<int>(wordCount);
        var artist = new List<int>(wordCount);
        var words = string.IsNullOrWhiteSpace(query)
            ? Array.Empty<string>()
            : query.Trim().Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);

        for (var i = 0; i < wordCount; i++)
        {
            if (i >= words.Length)
            {
                title.Add(0);
                artist.Add(0);
                continue;
            }
            var lexical = SearchQuery.CompileLexical(Analyzer.AnalyzeQuery(words[i]));
            if (lexical is null)
            {
                title.Add(0);
                artist.Add(0);
                continue;
            }
            title.Add(CountEraMatches("title_tok", lexical));
            artist.Add(CountEraMatches("artist_tok", lexical));
        }
        return (title, artist);
    }

    /// <summary>
    /// 统计单列表达式命中的曲目数（丢词重排用，替代已删除的 FTS 计数实现）。
    /// 语言 / 语法异常时按 0 处理，不阻断查询。
    /// </summary>
    private int CountEraMatches(string column, string lexical)
    {
        if (_era is null) return 0;
        try
        {
            var candidates = EraStore.EraQueryPlan.Execute(
                _era, $"{{{column}}} : ({lexical})", -1);
            var tracks = new HashSet<string>(StringComparer.Ordinal);
            foreach (var candidate in candidates) tracks.Add(candidate.TrackIdHex);
            return tracks.Count;
        }
        catch (Exception ex) when (ex is InvalidDataException or InvalidOperationException)
        {
            Log.LogWarn("indexer", $"dropped-term rerank count failed (treated as 0): {ex.Message}");
            return 0;
        }
    }

    /// <summary>
    /// 加载模糊层词典（T1-8）：扫描 EraStore 词典里可检索的拉丁 / 数字词条，
    /// 首次需要模糊趟时加载并缓存。只收 ASCII 小写 / 数字（CJK 由
    /// <see cref="SearchQuery.CjkVariants"/> 负责），与已删除的 FTS 词表语义一致。
    /// </summary>
    private IReadOnlyList<string> LoadEraVocabulary()
    {
        if (_fuzzyVocabulary is { } cached) return cached;

        var terms = new HashSet<string>(StringComparer.Ordinal);
        if (_era is not null)
        {
            ReadOnlySpan<EraStore.FieldId> wanted = stackalloc[]
            {
                EraStore.FieldId.Title,
                EraStore.FieldId.Artist,
                EraStore.FieldId.Album,
                EraStore.FieldId.Filename,
                EraStore.FieldId.Lyrics,
                EraStore.FieldId.LyricsTranslation,
            };
            try
            {
                foreach (var segment in _era.OpenPerSegment())
                {
                    foreach (var info in segment.Dict.ReadAll())
                    {
                        if (info.Key.Length == 0) continue;
                        var field = (EraStore.FieldId)info.Key[0];
                        if (!wanted.Contains(field)) continue;
                        var term = System.Text.Encoding.UTF8.GetString(
                            info.Key, 1, info.Key.Length - 1);
                        // 超长词条的不透明哈希（0x01 + MD5 hex）不参与模糊 / typo 枚举：
                        // 它既不是可拼写的词，也没有编辑距离语义，留在词表只会浪费扫描预算。
                        if (EraStore.TermCodec.IsCanonical(term)) continue;
                        if (LibraryDb.IsAsciiWord(term)) terms.Add(term);
                    }
                }
            }
            catch (Exception ex) when (ex is InvalidDataException or InvalidOperationException)
            {
                Log.LogWarn("indexer", $"fuzzy dictionary load failed, falling back to no dictionary filter: {ex.Message}");
                terms.Clear();
            }
        }

        var list = terms.ToList();
        list.Sort(StringComparer.Ordinal);
        _fuzzyVocabulary = list;
        return _fuzzyVocabulary;
    }
}
