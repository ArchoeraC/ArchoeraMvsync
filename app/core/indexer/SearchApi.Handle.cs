// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

namespace Archoera.Indexer;

/// <summary>
/// 查询句柄（<c>era_search_open</c> 的产物）：持有索引路径与打开时的元数据快照。
///
/// <para><b>S1 过渡</b>：句柄只存路径 + 快照，真正的只读连接仍由
/// <see cref="SearchSession"/> 的**进程级静态缓存**持有（按路径复用）；
/// <c>close</c> 会连同缓存一起丢弃。多句柄并存时因此共享同一份缓存——
/// S3 改成 per-handle 的 mmap / 结果 LRU 后再解除这个限制。</para>
/// </summary>
internal sealed class SearchApiHandle
{
    public SearchApiHandle(string indexPath, StoreMeta meta, string? libraryDbPath = null)
    {
        IndexPath = indexPath;
        Meta = meta;
        LibraryDbPath = libraryDbPath;
    }

    /// <summary>索引文件的绝对路径（<see cref="SearchSession"/> 按此复用会话）。</summary>
    public string IndexPath { get; }

    /// <summary>
    /// 源曲库路径（`options_json.libraryDb`，可空）。非空时查询期用它过滤已删除曲目（T2.9）；
    /// 库不可读则**不过滤**（失败开放），见 <see cref="SearchSession"/>。
    /// </summary>
    public string? LibraryDbPath { get; }

    /// <summary>打开时的元数据快照（<c>gen</c> / <c>schemaVersion</c> 从这里取）。</summary>
    public StoreMeta Meta { get; }

    /// <summary>响应里的 <c>gen</c>。</summary>
    public long Generation => Meta.AppliedGeneration;
}
