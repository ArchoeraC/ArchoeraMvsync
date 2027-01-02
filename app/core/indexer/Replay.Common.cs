// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Buffers;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Archoera.Indexer;

internal static partial class Replay
{
    private const string Usage = """
        usage: indexer replay run --index <search.db> --queries <queries.jsonl> --out <run.json>
                                 [--limit <n>] [--repeats <n>] [--commit <sha>] [--corpus-hash <hex>]
              indexer replay corpus --library <library.db> --tracks <n> --out <subset.db>
              indexer replay sample --log <queries-log.jsonl> --out <queries.jsonl>
                                    [--library <library.db> [--with-lyrics]]
                                    [--replay <n>] [--seed <int>] [--limit <n>]
              indexer replay compare --baseline <baseline.json> --run <run.json>
                                     [--out <diff.json>] [--allow-subset]
        """;

    private static int PrintHelp()
    {
        Console.Error.WriteLine(Usage);
        return 0;
    }

    /* ------------------------------------------------------------------ */
    /* 公共小工具                                                          */
    /* ------------------------------------------------------------------ */

    private static string? ReadString(JsonElement root, string name)
        => root.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String
            ? value.GetString()
            : null;

    /// <summary>中位数（偶数个取中间两者平均）。</summary>
    private static double Median(double[] samples)
    {
        if (samples.Length == 0) return 0.0;
        Array.Sort(samples);
        var mid = samples.Length / 2;
        return samples.Length % 2 == 1 ? samples[mid] : (samples[mid - 1] + samples[mid]) / 2.0;
    }

    private static string Sha256Hex(string text)
        => Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(text)));

    private static string WriteJson(Action<Utf8JsonWriter> body)
    {
        var buffer = new ArrayBufferWriter<byte>(256);
        using (var writer = new Utf8JsonWriter(buffer, new JsonWriterOptions { Indented = false }))
        {
            body(writer);
            writer.Flush();
        }
        return Encoding.UTF8.GetString(buffer.WrittenSpan);
    }

    private static int Fail(string message)
    {
        Log.LogError("replay", message);
        return 1;
    }
}
