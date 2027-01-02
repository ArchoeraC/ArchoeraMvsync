// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace Archoera.Indexer;

public sealed partial class IndexerEngine
{
    /* ------------------------------------------------------------------ */
    /* library.db 只读访问                                                 */
    /* ------------------------------------------------------------------ */

    private static SqliteConnection OpenLibraryReadOnly(string libraryPath)
    {
        var conn = new SqliteConnection(LibraryDb.ConnectionString(libraryPath, readOnly: true));
        conn.Open();
        return conn;
    }

    /// <summary>
    /// 轻量曲目计数（仅用于首条进度上报，不含任何列载荷）；失败时回退 0（不影响主流程）。
    /// </summary>
    private static int CountTracks(string libraryPath)
    {
        try
        {
            using var conn = OpenLibraryReadOnly(libraryPath);
            using var cmd = conn.CreateCommand();
            cmd.CommandText = "SELECT COUNT(*) FROM tracks";
            var value = cmd.ExecuteScalar();
            return value is null || value is DBNull
                ? 0
                : Convert.ToInt32(value, System.Globalization.CultureInfo.InvariantCulture);
        }
        catch (Exception ex)
        {
            Log.LogWarn("indexer", $"track stats failed: {ex.Message}");
            return 0;
        }
    }

    /// <summary>
    /// 阶段一：流式读取轻量列（<c>id/path/file_mtime</c> + <c>title/artists/album</c>），
    /// 不含歌词大列。<c>.lrc</c> 状态列按旧库能力条件选择（无侧车列的库自动降级）。
    /// </summary>
    private static IEnumerable<TrackProbe> ReadTrackProbes(string libraryPath, CancellationToken ct)
    {
        using var conn = OpenLibraryReadOnly(libraryPath);
        using var cmd = conn.CreateCommand();
        // .lrc 侧车由**扫描器**解析写入 library.db（v3 起）：
        //   lyrics_lrc / lyrics_lrc_trans / lyrics_lrc_romaji 存**原始文本**（保时间轴给播放侧），
        //   lrc_mtime / lrc_size 供脏集判定，lrc_checked 标识「本轮扫描已探测过侧车」。
        // 旧库（无这些列）自动降级为「无侧车」，不报错。
        // S6：元数据三列只用于内容哈希（原始 DB 文本，不做 JSON 解析）。
        var hasLrc = HasLrcColumns(conn);
        cmd.CommandText = hasLrc
            ? "SELECT id, path, file_mtime, title, artists, album, lrc_mtime, lrc_size "
              + "FROM tracks ORDER BY id"
            : "SELECT id, path, file_mtime, title, artists, album FROM tracks ORDER BY id";
        using var reader = cmd.ExecuteReader();
        while (reader.Read())
        {
            ct.ThrowIfCancellationRequested();
            var title = reader.IsDBNull(3) ? "" : reader.GetString(3);
            var artists = reader.IsDBNull(4) ? "" : reader.GetString(4);
            var album = reader.IsDBNull(5) ? "" : reader.GetString(5);
            yield return new TrackProbe
            {
                Id = reader.IsDBNull(0) ? "" : reader.GetString(0),
                Path = reader.IsDBNull(1) ? "" : reader.GetString(1),
                Mtime = reader.IsDBNull(2) ? 0 : reader.GetInt64(2),
                TitleRaw = title,
                ArtistsRaw = artists,
                AlbumRaw = album,
                MetaHash = EraStore.MetaHash.Compute(title, artists, album),
                LrcMtime = hasLrc && !reader.IsDBNull(6) ? reader.GetInt64(6) : 0,
                LrcSize = hasLrc && !reader.IsDBNull(7) ? reader.GetInt64(7) : 0,
            };
        }
    }

    /// <summary>library.db 是否带 .lrc 侧车列（旧库 / 未扫描过的新库为 false → 降级无侧车）。</summary>
    private static bool LibraryHasLrcColumns(string libraryPath)
    {
        try
        {
            using var conn = OpenLibraryReadOnly(libraryPath);
            return HasLrcColumns(conn);
        }
        catch
        {
            return false;
        }
    }

    /// <summary>打开的连接上判断 <c>tracks</c> 是否带 <c>.lrc</c> 侧车列（两者都在才算）。</summary>
    private static bool HasLrcColumns(SqliteConnection conn)
    {
        try
        {
            using var probe = conn.CreateCommand();
            probe.CommandText =
                "SELECT COUNT(*) FROM pragma_table_info('tracks') WHERE name IN ('lyrics_lrc','lrc_mtime')";
            return Convert.ToInt64(probe.ExecuteScalar() ?? 0L) >= 2;
        }
        catch
        {
            return false;
        }
    }

    /// <summary>
    /// 阶段二：按脏 id 分块取完整列（<c>WHERE id IN (…)</c>，参数化、<c>id</c> 为 TEXT），
    /// 返回按 <c>id</c> 索引的字典。仅对脏曲调用。
    /// </summary>
    private static Dictionary<string, TrackRecord> ReadTrackContents(
        string libraryPath, List<DirtyTrack> chunk, CancellationToken ct)
    {
        var map = new Dictionary<string, TrackRecord>(StringComparer.Ordinal);
        using var conn = OpenLibraryReadOnly(libraryPath);
        using var cmd = conn.CreateCommand();

        var placeholders = new string[chunk.Count];
        for (int i = 0; i < chunk.Count; i++)
        {
            placeholders[i] = "@p" + i;
            cmd.Parameters.AddWithValue(placeholders[i], chunk[i].Id);
        }
        var hasLrc = HasLrcColumns(conn);
        cmd.CommandText = hasLrc
            ? $"SELECT id, path, title, artists, album, lyrics, file_mtime, " +
              $"lyrics_lrc, lyrics_lrc_trans, lyrics_lrc_romaji, lrc_mtime, lrc_size " +
              $"FROM tracks WHERE id IN ({string.Join(',', placeholders)})"
            : $"SELECT id, path, title, artists, album, lyrics, file_mtime FROM tracks WHERE id IN ({string.Join(',', placeholders)})";

        using var reader = cmd.ExecuteReader();
        while (reader.Read())
        {
            ct.ThrowIfCancellationRequested();
            var record = new TrackRecord
            {
                Id = reader.IsDBNull(0) ? "" : reader.GetString(0),
                Path = reader.IsDBNull(1) ? "" : reader.GetString(1),
                Title = reader.IsDBNull(2) ? "" : reader.GetString(2),
                ArtistsRaw = reader.IsDBNull(3) ? "" : reader.GetString(3),
                ArtistText = ParseArtists(reader.IsDBNull(3) ? null : reader.GetString(3)),
                AlbumRaw = reader.IsDBNull(4) ? "" : reader.GetString(4),
                AlbumText = ParseAlbum(reader.IsDBNull(4) ? null : reader.GetString(4)),
                Lyrics = reader.IsDBNull(5) ? "" : reader.GetString(5),
                Mtime = reader.IsDBNull(6) ? 0 : reader.GetInt64(6),
                LrcText = hasLrc && !reader.IsDBNull(7) ? reader.GetString(7) : "",
                LrcTransText = hasLrc && !reader.IsDBNull(8) ? reader.GetString(8) : "",
                LrcRomajiText = hasLrc && !reader.IsDBNull(9) ? reader.GetString(9) : "",
                LrcMtime = hasLrc && !reader.IsDBNull(10) ? reader.GetInt64(10) : 0,
                LrcSize = hasLrc && !reader.IsDBNull(11) ? reader.GetInt64(11) : 0,
            };
            map[record.Id] = record;
        }
        return map;
    }

    /// <summary>解析 scanner 写入的 <c>artists</c> JSON 数组 <c>[{"name":"…"}]</c> 为空格连接文本。</summary>
    internal static string ParseArtists(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return "";
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (doc.RootElement.ValueKind != JsonValueKind.Array) return "";
            var names = new List<string>();
            foreach (var element in doc.RootElement.EnumerateArray())
            {
                if (element.ValueKind == JsonValueKind.Object
                    && element.TryGetProperty("name", out var name)
                    && name.ValueKind == JsonValueKind.String)
                {
                    var value = name.GetString();
                    if (!string.IsNullOrWhiteSpace(value)) names.Add(value);
                }
            }
            return string.Join(' ', names);
        }
        catch (JsonException)
        {
            return "";
        }
    }

    /// <summary>解析 scanner 写入的 <c>album</c> JSON 对象 <c>{"name":"…"}</c> 的 name。</summary>
    internal static string ParseAlbum(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return "";
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (doc.RootElement.ValueKind != JsonValueKind.Object) return "";
            if (doc.RootElement.TryGetProperty("name", out var name) && name.ValueKind == JsonValueKind.String)
                return name.GetString() ?? "";
            return "";
        }
        catch (JsonException)
        {
            return "";
        }
    }

    /// <summary>
    /// 读取 <c>_scanner_meta(generation INTEGER)</c> 的世代水位线（只读）。
    /// 表/行缺失时返回 0（前向兼容，不报错）。
    /// </summary>
    private static long ReadScannerGeneration(string libraryPath)
    {
        try
        {
            using var conn = OpenLibraryReadOnly(libraryPath);
            using (var probe = conn.CreateCommand())
            {
                probe.CommandText = "SELECT 1 FROM sqlite_master WHERE type='table' AND name='_scanner_meta' LIMIT 1";
                if (probe.ExecuteScalar() is null) return 0;
            }
            using var cmd = conn.CreateCommand();
            cmd.CommandText = "SELECT generation FROM _scanner_meta LIMIT 1";
            var value = cmd.ExecuteScalar();
            return value is null || value is DBNull ? 0 : Convert.ToInt64(value, System.Globalization.CultureInfo.InvariantCulture);
        }
        catch (Exception ex)
        {
            Log.LogWarn("indexer", $"read _scanner_meta failed (treated as generation 0): {ex.Message}");
            return 0;
        }
    }
}
