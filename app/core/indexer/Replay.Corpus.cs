// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Globalization;
using System.Text;
using Microsoft.Data.Sqlite;

namespace Archoera.Indexer;

internal static partial class Replay
{
    /* ------------------------------------------------------------------ */
    /* replay corpus                                                       */
    /* ------------------------------------------------------------------ */

    /// <summary>corpus 子命令单批 IN(...) 的参数个数（SQLite 默认参数上限 999）。</summary>
    private const int InsertBatchSize = 500;

    private static int BuildCorpus(string[] args)
    {
        string? libraryPath = null;
        string? outPath = null;
        int? trackCount = null;

        for (var i = 0; i < args.Length; i++)
        {
            switch (args[i])
            {
                case "--library" when i + 1 < args.Length: libraryPath = args[++i]; break;
                case "--out" when i + 1 < args.Length: outPath = args[++i]; break;
                case "--tracks" when i + 1 < args.Length && int.TryParse(args[++i], out var n) && n > 0:
                    trackCount = n;
                    break;
                case "-h" or "--help":
                    return PrintHelp();
            }
        }

        if (libraryPath is null || !File.Exists(libraryPath))
            return Fail($"library not found: {libraryPath ?? "(未指定 --library)"}");
        if (trackCount is null)
            return Fail("missing / invalid --tracks <n> (needs a positive integer)");
        if (outPath is null)
            return Fail("missing --out <subset.db>");

        try
        {
            var ids = ReadTrackIds(libraryPath);
            if (ids.Count == 0) return Fail($"library has no tracks: {libraryPath}");

            // 选片与排序都只用 sha256(track_id)：同一 id 集合在任何机器上都得到同一子集。
            var selected = ids
                .Select(id => (Id: id, Digest: Sha256Hex(id)))
                .OrderBy(entry => entry.Digest, StringComparer.Ordinal)
                .Take(trackCount.Value)
                .ToList();
            var corpusHash = Sha256Hex(string.Join('\n', selected.Select(entry => entry.Id)));

            var fullOut = Path.GetFullPath(outPath);
            var outDir = Path.GetDirectoryName(fullOut);
            if (!string.IsNullOrEmpty(outDir)) Directory.CreateDirectory(outDir);
            // 覆盖写：连 WAL 侧车一起清掉，避免旧日志回放到新库。
            foreach (var suffix in new[] { "", "-wal", "-shm" })
            {
                var candidate = fullOut + suffix;
                if (File.Exists(candidate)) File.Delete(candidate);
            }

            var ddl = ReadTracksDdl(libraryPath);
            var actual = WriteSubset(libraryPath, fullOut, ddl, selected.Select(entry => entry.Id).ToList());

            var json = WriteJson(w =>
            {
                w.WriteStartObject();
                w.WriteString("corpus", "subset");
                w.WriteNumber("tracks", actual);
                w.WriteString("hash", corpusHash);
                w.WriteString("out", fullOut);
                w.WriteEndObject();
            });
            Console.WriteLine(json);
            File.WriteAllText(fullOut + ".corpus.json", json, new UTF8Encoding(encoderShouldEmitUTF8Identifier: false));
            return 0;
        }
        catch (Exception ex) when (ex is SqliteException or IOException or UnauthorizedAccessException or ArgumentException)
        {
            return Fail($"build subset failed: {ex.Message}");
        }
    }

    /// <summary>只读打开曲库，读出全部非空 <c>tracks.id</c>。</summary>
    private static List<string> ReadTrackIds(string libraryPath)
    {
        var ids = new List<string>();
        using var conn = new SqliteConnection(LibraryDb.ConnectionString(libraryPath, readOnly: true));
        conn.Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "SELECT id FROM tracks";
        using var reader = cmd.ExecuteReader();
        while (reader.Read())
        {
            if (reader.IsDBNull(0)) continue;
            var id = reader.GetString(0);
            if (id.Length > 0) ids.Add(id);
        }
        return ids;
    }

    /// <summary>取原库 <c>CREATE TABLE tracks</c> 的 DDL（不复制索引 / 触发器）。</summary>
    private static string ReadTracksDdl(string libraryPath)
    {
        using var conn = new SqliteConnection(LibraryDb.ConnectionString(libraryPath, readOnly: true));
        conn.Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'tracks'";
        var ddl = cmd.ExecuteScalar() as string;
        if (string.IsNullOrWhiteSpace(ddl))
            throw new InvalidOperationException("library is missing the tracks table definition");
        return ddl;
    }

    /// <summary>
    /// 建 <paramref name="outPath"/> 的 tracks 表，并把选中的曲目行从只读源库逐行搬入；返回实际行数。
    ///
    /// 不走 <c>ATTACH</c>：SQLite 会把主库的只读标志**传播给附加库**，只读源库下的
    /// 附加库无法建表 / 写入（实测 `attempt to write a readonly database`）。因此保持
    /// 源库只读连接、目标库可写连接，按同一批 id 分块 <c>SELECT *</c> → 参数化
    /// <c>INSERT</c>；两张表 DDL 完全一致，列序相同。
    /// </summary>
    private static long WriteSubset(string libraryPath, string outPath, string sourceDdl, List<string> ids)
    {
        var openParen = sourceDdl.IndexOf('(');
        if (openParen < 0) throw new InvalidOperationException("tracks table DDL is missing column definitions");
        // 只保留列定义部分，表名统一为 tracks（新建的独立库，无需前缀）。
        var createSql = "CREATE TABLE tracks " + sourceDdl[openParen..];

        using var outConn = new SqliteConnection(LibraryDb.ConnectionString(outPath));
        outConn.Open();
        using (var create = outConn.CreateCommand())
        {
            create.CommandText = createSql;
            create.ExecuteNonQuery();
        }

        using var srcConn = new SqliteConnection(LibraryDb.ConnectionString(libraryPath, readOnly: true));
        srcConn.Open();

        // 列名取自源库 tracks；SELECT * 的列序与 pragma_table_info 的 cid 序一致。
        var columns = ReadColumnNames(srcConn);
        if (columns.Count == 0) throw new InvalidOperationException("tracks table has no columns");
        var columnList = string.Join(", ", columns.Select(QuoteIdentifier));
        var valueList = string.Join(", ", Enumerable.Range(0, columns.Count)
            .Select(i => "@p" + i.ToString(CultureInfo.InvariantCulture)));

        using var insert = outConn.CreateCommand();
        insert.CommandText = $"INSERT INTO tracks ({columnList}) VALUES ({valueList})";
        for (var i = 0; i < columns.Count; i++)
            insert.Parameters.Add(new SqliteParameter("@p" + i.ToString(CultureInfo.InvariantCulture), null));

        long inserted = 0;
        using var tx = outConn.BeginTransaction();
        insert.Transaction = tx;

        for (var start = 0; start < ids.Count; start += InsertBatchSize)
        {
            var count = Math.Min(InsertBatchSize, ids.Count - start);
            using var select = srcConn.CreateCommand();
            var parameters = new string[count];
            for (var i = 0; i < count; i++)
            {
                parameters[i] = "@id" + i.ToString(CultureInfo.InvariantCulture);
                select.Parameters.AddWithValue(parameters[i], ids[start + i]);
            }
            select.CommandText = $"SELECT * FROM tracks WHERE id IN ({string.Join(',', parameters)})";

            using var reader = select.ExecuteReader();
            while (reader.Read())
            {
                for (var col = 0; col < insert.Parameters.Count; col++)
                    insert.Parameters[col].Value = reader.GetValue(col);
                insert.ExecuteNonQuery();
                inserted++;
            }
        }

        tx.Commit();
        return inserted;
    }

    private static List<string> ReadColumnNames(SqliteConnection conn)
    {
        var names = new List<string>();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "SELECT name FROM pragma_table_info('tracks') ORDER BY cid";
        using var reader = cmd.ExecuteReader();
        while (reader.Read()) names.Add(reader.GetString(0));
        return names;
    }

    private static string QuoteIdentifier(string name) => "\"" + name.Replace("\"", "\"\"") + "\"";
}
