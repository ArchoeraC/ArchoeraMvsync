// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using Archoera.Indexer.EraStore;

namespace Archoera.Indexer.Tests;

/// <summary>
/// EraStore P2：倒排 + 位置 + tf 位图 + 跳块。
/// 黄金夹具直接取设计文档 §3.3.0.14 的 <c>晴天</c>（doc0 / doc1），要求逐字节一致。
/// </summary>
internal static class EraStorePostingsTests
{
    public static void Run()
    {
        SingleBlockRoundTrip();
        TfExceptionTable();
        MultiBlockAndAdvance();
        DocsPacked();
        PositionDeltas();
        PostingsCorruption();
        GoldenQingTian();
    }

    private static (byte[] Postings, byte[] Positions) Write(IReadOnlyList<PostingEntry> entries)
    {
        var postings = new ByteWriter();
        var positions = new ByteWriter();
        PostingsWriter.WriteTerm(postings, positions, entries);
        return (postings.ToArray(), positions.ToArray());
    }

    /// <summary>全 tf=1 + 位置，单块往返。</summary>
    private static void SingleBlockRoundTrip()
    {
        var entries = new[]
        {
            new PostingEntry(0, 1, new[] { 0 }),
            new PostingEntry(2, 2, new[] { 0, 1 }),
            new PostingEntry(3, 1, new[] { 5 }),
        };
        var (postings, positions) = Write(entries);
        var reader = new PostingsReader(postings, positions);

        Program.Check("single postings block: the block header has doc_count=3", postings[0] == 3 && postings[1] == 0,
            $"{postings[0]},{postings[1]}");

        var decoded = reader.DecodeAll(0, 3);
        var ok = decoded.Count == 3;
        for (var i = 0; i < decoded.Count && ok; i++)
        {
            ok = decoded[i].Doc == entries[i].Doc
                && decoded[i].Tf == entries[i].Tf
                && decoded[i].Positions is not null
                && decoded[i].Positions!.SequenceEqual(entries[i].Positions!);
        }
        Program.Check("single postings block: round trip", ok, decoded.Count.ToString());
    }

    /// <summary>tf&gt;1 例外表：doc5 tf=3，位图 bit5=0，例外表含 index 5 / tf 3。</summary>
    private static void TfExceptionTable()
    {
        var entries = new PostingEntry[10];
        for (var i = 0; i < entries.Length; i++)
            entries[i] = new PostingEntry(i, i == 5 ? 3 : 1, null);

        // 强制 varint doc 序列 + 满 16B 位图，逐字节保持 O11 之前的布局。
        byte[] postings;
        byte[] positions;
        try
        {
            PostingsWriter.DebugForceDocsPacked = false;
            PostingsWriter.DebugForceFullBitmap = true;
            (postings, positions) = Write(entries);
        }
        finally
        {
            PostingsWriter.DebugForceDocsPacked = null;
            PostingsWriter.DebugForceFullBitmap = false;
        }
        var reader = new PostingsReader(postings, positions);

        // 块头 14 + 位图 16 + 10 条 doc（各 1B）+ 例外（index 1B + tf 1B）+ pos_off 4。
        Program.Check("tf exception: block length", postings.Length == 14 + 16 + 10 + 2 + 4,
            postings.Length.ToString());

        var bitmap0 = postings[14];
        Program.Check("tf exception: bitmap[0]=0xDF with bit5=0",
            bitmap0 == 0xDF && (bitmap0 & 0x20) == 0, $"0x{bitmap0:X2}");
        Program.Check("tf exception: bitmap[1]=0x03", postings[15] == 0x03, $"0x{postings[15]:X2}");
        Program.Check("tf exception: tf_exc_count=1", postings[13] == 1, postings[13].ToString());

        var excAt = 14 + 16 + 10;
        Program.Check("tf exception: the table entry has index=5 tf=3",
            postings[excAt] == 5 && postings[excAt + 1] == 3,
            $"{postings[excAt]},{postings[excAt + 1]}");

        var decoded = reader.DecodeAll(0, 10);
        var tfOk = decoded.Count == 10;
        for (var i = 0; i < decoded.Count && tfOk; i++)
            tfOk = decoded[i].Tf == (i == 5 ? 3 : 1) && decoded[i].Positions is null;
        Program.Check("tf exception: the decoded tf is correct", tfOk, decoded.Count.ToString());
    }

    /// <summary>300 doc 跨 3 块；DecodeAll 顺序正确，Advance(150) 落到 150。</summary>
    private static void MultiBlockAndAdvance()
    {
        var entries = new PostingEntry[300];
        for (var i = 0; i < entries.Length; i++)
            entries[i] = new PostingEntry(i, 1, null);

        var (postings, positions) = Write(entries);
        var reader = new PostingsReader(postings, positions);

        var decoded = reader.DecodeAll(0, 300);
        var ordered = decoded.Count == 300;
        for (var i = 0; i < decoded.Count && ordered; i++)
            ordered = decoded[i].Doc == i && decoded[i].Tf == 1;
        Program.Check("multi-block postings: 300 entries in order", ordered, decoded.Count.ToString());

        var cursor = reader.Open(0, 300);
        var advanced = cursor.Advance(150);
        Program.Check("multi-block postings: Advance(150) hits doc=150",
            advanced && cursor.CurrentDoc == 150 && cursor.CurrentTf == 1,
            $"{advanced}/{cursor.CurrentDoc}");
        Program.Check("multi-block postings: Advance(9999) exhausts", !cursor.Advance(9999),
            cursor.CurrentDoc.ToString());
    }

    /// <summary>
    /// O11：doc 序列按块位打包（Δ LSB-first）+ 自动选择较小块体；稀疏 / 单点 / 大 Δ 往返；
    /// 强制 varint 与强制 packed 的逐字节断言；未知 flags 位被拒。
    /// </summary>
    private static void DocsPacked()
    {
        // 10 条连续 doc（Δ=1）：varint 10B vs packed 1(width)+2 = 3B → 自动 packed。
        var entries = new PostingEntry[10];
        for (var i = 0; i < entries.Length; i++)
            entries[i] = new PostingEntry(i, 1, null);

        var (postings, positions) = Write(entries);
        var flags = postings[8];
        Program.Check("doc bit packing: packed is chosen automatically", (flags & 0x02) != 0, $"flags=0x{flags:X2}");
        Program.Check("doc bit packing: the tf bitmap is trimmed", (flags & 0x04) != 0, $"flags=0x{flags:X2}");
        Program.Check("doc bit packing: block length 23B", postings.Length == 23, postings.Length.ToString());
        // 14 头 + 2 位图（bit0..9）+ width=1 + 打包 Δ[0,1×9] = FE 03 + pos_off 4。
        Program.Check("doc bit packing: the block body matches byte for byte",
            Convert.ToHexString(postings.AsSpan(16)) == "01FE0300000000",
            Convert.ToHexString(postings.AsSpan(16)));

        var decoded = new PostingsReader(postings, positions).DecodeAll(0, 10);
        var ok = decoded.Count == 10;
        for (var i = 0; i < decoded.Count && ok; i++) ok = decoded[i].Doc == i;
        Program.Check("doc bit packing: round trip", ok, decoded.Count.ToString());

        // 强制 varint：同上输入，doc 序列 10B。
        try
        {
            PostingsWriter.DebugForceDocsPacked = false;
            (postings, positions) = Write(entries);
        }
        finally
        {
            PostingsWriter.DebugForceDocsPacked = null;
        }
        Program.Check("doc bit packing: forced varint gives a 30B block", postings.Length == 30,
            postings.Length.ToString());
        Program.Check("doc bit packing: forced varint keeps only the trimmed flags bit",
            postings[8] == 0x04, $"flags=0x{postings[8]:X2}");
        Program.Check("doc bit packing: forced varint round trips",
            new PostingsReader(postings, positions).DecodeAll(0, 10)
                .Select(e => e.Doc).SequenceEqual(Enumerable.Range(0, 10)));

        // 稀疏 / 单点 0 / 大 Δ：宽 31 时 packed 可能更大 → 自动回落 varint；两者都能往返。
        var sparse = new[] { new PostingEntry(0, 1, null), new PostingEntry(5, 1, null),
            new PostingEntry(100, 1, null), new PostingEntry(int.MaxValue - 1, 1, null) };
        (postings, positions) = Write(sparse);
        Program.Check("doc bit packing: sparse large deltas fall back to varint", (postings[8] & 0x02) == 0,
            $"flags=0x{postings[8]:X2}");
        Program.Check("doc bit packing: sparse large deltas round trip",
            new PostingsReader(postings, positions).DecodeAll(0, 4)
                .Select(e => e.Doc).SequenceEqual(sparse.Select(e => e.Doc)));

        // 强制 packed + 单个 doc 0 → width=0、打包 0 字节。
        try
        {
            PostingsWriter.DebugForceDocsPacked = true;
            (postings, positions) = Write(new[] { new PostingEntry(0, 1, null) });
        }
        finally
        {
            PostingsWriter.DebugForceDocsPacked = null;
        }
        Program.Check("doc bit packing: a single doc 0 uses width=0",
            postings[8] == 0x06 && postings[15] == 0,
            $"flags=0x{postings[8]:X2} width={postings[15]}");
        Program.Check("doc bit packing: a single doc 0 round trips",
            new PostingsReader(postings, positions).DecodeAll(0, 1)[0].Doc == 0);

        // 未知 flags 位 0x08：重算 CRC 后仍必须拒绝。
        var bad = (byte[])postings.Clone();
        bad[8] |= 0x08;
        System.Buffers.Binary.BinaryPrimitives.WriteUInt32LittleEndian(
            bad.AsSpan(9, 4), Crc32C.Compute(bad.AsSpan(14)));
        var threw = false;
        try
        {
            _ = new PostingsReader(bad, positions).DecodeAll(0, 1);
        }
        catch (InvalidDataException)
        {
            threw = true;
        }
        Program.Check("doc bit packing: unknown flag bits are rejected", threw);
    }

    /// <summary>位置 Δ 编码往返 [0,2,5,9]；O8 自动选位打包，强制 varint 时逐字节不变。</summary>
    private static void PositionDeltas()
    {
        var entries = new[] { new PostingEntry(7, 4, new[] { 0, 2, 5, 9 }) };
        var (postings, positions) = Write(entries);
        var decoded = new PostingsReader(postings, positions).DecodeAll(0, 1);

        Program.Check("position delta: round trip [0,2,5,9]",
            decoded.Count == 1 && decoded[0].Positions is not null
            && decoded[0].Positions!.SequenceEqual(new[] { 0, 2, 5, 9 }),
            decoded.Count == 1 && decoded[0].Positions is not null
                ? string.Join(',', decoded[0].Positions!)
                : "miss");
        Program.Check("position delta: O8 chooses bit packing automatically", (positions[6] & 0x02) != 0,
            $"flags=0x{positions[6]:X2}");
        // doc_delta=7 / pos_count=4 / width=3 / Δ[0,2,3,4] LSB-first → D0 08。
        Program.Check("position delta: the packed body matches byte for byte (LSB first)",
            Convert.ToHexString(positions.AsSpan(12)) == "070403D008",
            Convert.ToHexString(positions.AsSpan(12)));

        // 强制 varint：位置块体：doc_delta=7 → 07；pos_count=4 → 04；位置 Δ = 0,2,3,4。
        try
        {
            PostingsWriter.DebugForcePositionsPacked = false;
            (postings, positions) = Write(entries);
        }
        finally
        {
            PostingsWriter.DebugForcePositionsPacked = null;
        }
        Program.Check("position delta: the varint body matches byte for byte",
            Convert.ToHexString(positions.AsSpan(12)) == "070400020304",
            Convert.ToHexString(positions.AsSpan(12)));
        Program.Check("position delta: varint flags only carry bit0", positions[6] == 0x01,
            $"flags=0x{positions[6]:X2}");
    }

    private static void PostingsCorruption()
    {
        var entries = new[] { new PostingEntry(0, 1, new[] { 0 }) };
        var (postings, positions) = Write(entries);

        postings[^1] ^= 0xFF; // 翻转 pos_off 最低字节，CRC 必然不符
        var threw = false;
        try
        {
            _ = new PostingsReader(postings, positions).DecodeAll(0, 1);
        }
        catch (InvalidDataException)
        {
            threw = true;
        }
        Program.Check("postings corruption: a CRC mismatch throws InvalidDataException", threw);
    }

    /// <summary>§3.3.0.14：<c>晴天</c>（doc0 / doc1，tf=1，位置各 [0]）逐字节。</summary>
    private static void GoldenQingTian()
    {
        var entries = new[]
        {
            new PostingEntry(0, 1, new[] { 0 }),
            new PostingEntry(1, 1, new[] { 0 }),
        };
        byte[] postings;
        byte[] positions;
        try
        {
            // 黄金夹具保留 O11 之前的 16B 满位图布局。
            PostingsWriter.DebugForceFullBitmap = true;
            (postings, positions) = Write(entries);
        }
        finally
        {
            PostingsWriter.DebugForceFullBitmap = false;
        }

        Program.Check("postings golden: segment length 36B", postings.Length == 36, postings.Length.ToString());
        Program.Check("position golden: segment length 18B", positions.Length == 18, positions.Length.ToString());

        var postingsCrc = System.Buffers.Binary.BinaryPrimitives.ReadUInt32LittleEndian(postings.AsSpan(9));
        var expectedPostings =
            "0200" +                    // doc_count = 2
            "01000000" +                // last_doc = 1
            "0100" +                    // max_tf = 1
            "01" +                      // flags = has_positions
            Convert.ToHexString(postings.AsSpan(9, 4)) + // crc32c（覆盖块头之后，按存储字节序）
            "00" +                      // tf_exc_count = 0
            "03" + new string('0', 30) + // tf 位图 16B：bit0/bit1
            "0001" +                    // doc 序列：0, 1（delta 1）
            "00000000";                 // pos_off = 0（位置段首块）
        var actualPostings = Convert.ToHexString(postings);
        Program.Check("postings golden: byte for byte", actualPostings == expectedPostings, actualPostings);
        Program.Check("postings golden: the CRC covers the block body",
            postingsCrc == Crc32C.Compute(postings.AsSpan(14)), $"0x{postingsCrc:X8}");

        var positionsCrc = System.Buffers.Binary.BinaryPrimitives.ReadUInt32LittleEndian(positions.AsSpan(8));
        var expectedPositions =
            "0200" +                    // doc_count = 2
            "01000000" +                // last_doc = 1
            "01" +                      // flags = has_positions
            "00" +                      // reserved
            Convert.ToHexString(positions.AsSpan(8, 4)) + // crc32c（覆盖块头之后，按存储字节序）
            "000100" +                  // doc0: delta 0 / pos_count 1 / pos 0
            "010100";                   // doc1: delta 1 / pos_count 1 / pos 0
        var actualPositions = Convert.ToHexString(positions);
        Program.Check("position golden: byte for byte", actualPositions == expectedPositions, actualPositions);
        Program.Check("position golden: the CRC covers the block body",
            positionsCrc == Crc32C.Compute(positions.AsSpan(12)), $"0x{positionsCrc:X8}");
    }
}
