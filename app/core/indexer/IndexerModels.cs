// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

namespace Archoera.Indexer;

/// <summary>
/// 阶段一（脏集探测）轻量行：<c>id/path/file_mtime</c> + 元数据三列（算内容哈希用），
/// **不含歌词大列**。
/// </summary>
internal sealed class TrackProbe
{
    public string Id { get; init; } = "";
    public string Path { get; init; } = "";
    public long Mtime { get; init; }

    /// <summary><c>tracks.lrc_mtime</c>（scanner 写入的侧车 mtime；0 = 无侧车 / 未探测）。</summary>
    public long LrcMtime { get; init; }

    /// <summary><c>tracks.lrc_size</c>（scanner 写入的侧车聚合字节；0 = 无侧车 / 未探测）。</summary>
    public long LrcSize { get; init; }

    /// <summary><c>tracks.title</c> 原始文本（S6 元数据哈希原料）。</summary>
    public string TitleRaw { get; init; } = "";

    /// <summary><c>tracks.artists</c> 原始 JSON 文本（S6 元数据哈希原料，不解析）。</summary>
    public string ArtistsRaw { get; init; } = "";

    /// <summary><c>tracks.album</c> 原始文本（S6 元数据哈希原料，不解析）。</summary>
    public string AlbumRaw { get; init; } = "";

    /// <summary>
    /// 由三段原始文本算出的元数据内容哈希（<see cref="EraStore.MetaHash"/>，S6）。
    /// 与 DocStore v6 的 <c>meta_hash</c> 同一定义；不符即判脏。
    /// </summary>
    public ulong MetaHash { get; init; }
}

/// <summary>曲库 <c>tracks</c> 行的分析期只读投影（阶段二按脏 id 取内容）。</summary>
internal sealed class TrackRecord
{
    public string Id { get; init; } = "";
    public string Path { get; init; } = "";
    public string Title { get; init; } = "";
    public string ArtistText { get; init; } = "";
    public string AlbumText { get; init; } = "";

    /// <summary><c>tracks.artists</c> 原始 JSON 文本（S6 哈希原料；与 <see cref="ArtistText"/> 并存）。</summary>
    public string ArtistsRaw { get; init; } = "";

    /// <summary><c>tracks.album</c> 原始文本（S6 哈希原料；与 <see cref="AlbumText"/> 并存）。</summary>
    public string AlbumRaw { get; init; } = "";

    public string Lyrics { get; init; } = "";
    public long Mtime { get; init; }

    /// <summary>主 <c>.lrc</c> 侧车**原始文本**（scanner 写入；空 = 无侧车）。</summary>
    public string LrcText { get; init; } = "";

    /// <summary>显式译文侧车 <c>&lt;name&gt;.trans.lrc</c> 原始文本（可空）。</summary>
    public string LrcTransText { get; init; } = "";

    /// <summary>显式音译侧车 <c>&lt;name&gt;.romaji.lrc</c> 原始文本（可空）。</summary>
    public string LrcRomajiText { get; init; } = "";

    /// <summary>侧车聚合 mtime（scanner 写入；与阶段一脏集判定同源）。</summary>
    public long LrcMtime { get; init; }

    /// <summary>侧车聚合字节大小（scanner 写入）。</summary>
    public long LrcSize { get; init; }
}
