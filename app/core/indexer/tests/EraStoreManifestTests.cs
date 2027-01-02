// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Buffers.Binary;
using System.Text;
using Archoera.Indexer.EraStore;

namespace Archoera.Indexer.Tests;

/// <summary>
/// EraStore P3：Manifest + 双提交槽 + open/恢复（设计文档 §3.3.0.1 / §3.8.2.5）。
/// 覆盖两槽轮换与"槽前 / 槽后"崩溃点，以及 CURRENT 指针的原子替换。
/// </summary>
internal static class EraStoreManifestTests
{
    public static void Run()
    {
        var dir = Path.Combine(Path.GetTempPath(), "archoera-erastore-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        try
        {
            var path = Path.Combine(dir, "search-1.eraindex");
            EmptyFile(path);
            Lifecycle(path);
            CrashBeforeSlot(path);
            CrashAfterSlot(path);
            TornSlot(path);
            HeaderCorruption(dir);
            ManifestParseBounds();
            CurrentPointerBehavior(dir);
        }
        finally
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

    /// <summary>1. CreateNew + Open → HasCommit=false，Gen=0。</summary>
    private static void EmptyFile(string path)
    {
        using (var file = IndexFile.CreateNew(path, new byte[EraFormat.FileUuidBytes], 1_700_000_000_000))
        {
            Program.Check("new file: HasCommit=false", !file.HasCommit);
            Program.Check("new file: Gen=0", file.Gen == 0, file.Gen.ToString());
            Program.Check("new file: CurrentSlotIndex=-1", file.CurrentSlotIndex == -1,
                file.CurrentSlotIndex.ToString());
            Program.Check("new file: Current=null", file.Current is null);
        }

        Program.Check("new file: the length is 128", new FileInfo(path).Length == EraFormat.DataStart,
            new FileInfo(path).Length.ToString());

        using (var file = IndexFile.Open(path))
        {
            Program.Check("reopening an empty file: HasCommit=false", !file.HasCommit);
            Program.Check("reopening an empty file: Gen=0", file.Gen == 0, file.Gen.ToString());
        }
    }

    /// <summary>2/3. 追加两段 + Commit(gen=1/2)，校验轮换与字节回读。</summary>
    private static void Lifecycle(string path)
    {
        var body1 = Encoding.UTF8.GetBytes("docstore-body");
        var body2 = new byte[] { 1, 2, 3, 4, 5 };
        SectionRef first;
        SectionRef second;

        using (var file = IndexFile.Open(path))
        {
            first = file.AppendSection(SectionKind.DocStore, body1, docs: 1);
            second = file.AppendSection(SectionKind.Dict, body2);

            Program.Check("append: the first segment starts at offset 128", first.Offset == EraFormat.DataStart,
                first.Offset.ToString());
            Program.Check("append: the next segment offset continues",
                second.Offset == EraFormat.DataStart + (ulong)body1.Length, second.Offset.ToString());
            Program.Check("append: segment length and CRC",
                first.Length == (uint)body1.Length && first.Crc == Crc32C.Compute(body1),
                $"len={first.Length} crc=0x{first.Crc:X8}");

            var manifest = new Manifest
            {
                Gen = 1,
                DocCount = 1,
                LiveBytes = body1.Length + body2.Length,
            };
            manifest.Sections.Add(first);
            manifest.Sections.Add(second);
            file.Commit(manifest);

            Program.Check("commit: HasCommit", file.HasCommit);
            Program.Check("commit: Gen=1", file.Gen == 1, file.Gen.ToString());
            Program.Check("commit: the first write lands in slot 0", file.CurrentSlotIndex == 0,
                file.CurrentSlotIndex.ToString());
        }

        using (var file = IndexFile.Open(path))
        {
            Program.Check("reopen gen1: Gen=1", file.Gen == 1, file.Gen.ToString());
            var manifest = file.Current;
            Program.Check("reopen gen1: Current is non-null", manifest is not null);
            Program.Check("reopen gen1: 2 segments", manifest!.Sections.Count == 2,
                manifest.Sections.Count.ToString());

            var s0 = manifest.Sections[0];
            var s1 = manifest.Sections[1];
            Program.Check("reopen gen1: segment 0 metadata agrees",
                s0.Kind == SectionKind.DocStore && s0.Offset == first.Offset
                && s0.Length == first.Length && s0.Crc == first.Crc && s0.Docs == 1,
                $"{s0.Kind}/{s0.Offset}/{s0.Length}/{s0.Crc:X8}/{s0.Docs}");
            Program.Check("reopen gen1: segment 1 metadata agrees",
                s1.Kind == SectionKind.Dict && s1.Offset == second.Offset
                && s1.Length == second.Length && s1.Crc == second.Crc && s1.Docs == 0,
                $"{s1.Kind}/{s1.Offset}/{s1.Length}/{s1.Crc:X8}/{s1.Docs}");
            Program.Check("reopen gen1: the anchors keep their defaults",
                manifest.Format == EraFormat.FormatVersion
                && manifest.Anchors.IndexFormat == EraFormat.IndexFormat
                && manifest.Anchors.TokenizerVersion == 5,
                $"{manifest.Format}/{manifest.Anchors.IndexFormat}/{manifest.Anchors.TokenizerVersion}");

            var bytes = File.ReadAllBytes(path);
            Program.Check("reopen gen1: segment 0 bytes read back",
                bytes.AsSpan((int)s0.Offset, (int)s0.Length).SequenceEqual(body1));
            Program.Check("reopen gen1: segment 1 bytes read back",
                bytes.AsSpan((int)s1.Offset, (int)s1.Length).SequenceEqual(body2));
        }

        using (var file = IndexFile.Open(path))
        {
            var manifest = new Manifest { Gen = 2, DocCount = 1 };
            manifest.Sections.AddRange(file.Current!.Sections);
            file.Commit(manifest);
            Program.Check("commit gen2: writes slot 1", file.CurrentSlotIndex == 1,
                file.CurrentSlotIndex.ToString());
        }

        using (var file = IndexFile.Open(path))
        {
            Program.Check("rotation: Gen=2", file.Gen == 2, file.Gen.ToString());
            var slot0 = file.ReadSlot(0);
            var slot1 = file.ReadSlot(1);
            Program.Check("rotation: the two slots report gen 1 and gen 2", slot0.Gen == 1 && slot1.Gen == 2,
                $"{slot0.Gen}/{slot1.Gen}");
            Program.Check("rotation: slot_seq increments", slot1.SlotSeq > slot0.SlotSeq,
                $"{slot0.SlotSeq} -> {slot1.SlotSeq}");
            Program.Check("rotation: the current slot points at gen2",
                file.CurrentSlotIndex == 1 && file.Current!.Gen == 2,
                file.CurrentSlotIndex.ToString());
        }
    }

    /// <summary>4. "槽前崩溃"：尾部未提交垃圾 / 未写槽的合法 Manifest 都被忽略。</summary>
    private static void CrashBeforeSlot(string path)
    {
        using (var stream = new FileStream(path, FileMode.Append, FileAccess.Write))
            stream.Write(new byte[] { 0xDE, 0xAD, 0xBE, 0xEF, 0x00, 0x11, 0x22 });

        using (var file = IndexFile.Open(path))
        {
            Program.Check("crash before the slot write: trailing garbage is ignored", file.Gen == 2 && file.HasCommit,
                file.Gen.ToString());
        }

        var orphan = new Manifest { Gen = 3 };
        orphan.Sections.Add(new SectionRef
        {
            Kind = SectionKind.Stats,
            Offset = EraFormat.DataStart,
            Length = 4,
            Crc = 0,
            Docs = 0,
        });
        using (var stream = new FileStream(path, FileMode.Append, FileAccess.Write))
            stream.Write(orphan.ToJsonBytes());

        using (var file = IndexFile.Open(path))
        {
            Program.Check("crash before the slot write: an unwritten manifest is ignored",
                file.Gen == 2 && file.Current!.Gen == 2, file.Gen.ToString());
        }
    }

    /// <summary>5. "槽后崩溃"：槽已落盘 → 新 gen 生效。</summary>
    private static void CrashAfterSlot(string path)
    {
        using (var file = IndexFile.Open(path))
        {
            var manifest = new Manifest { Gen = 3, DocCount = 1 };
            manifest.Sections.AddRange(file.Current!.Sections);
            file.Commit(manifest);
            Program.Check("commit right after the slot: writes slot 0", file.CurrentSlotIndex == 0,
                file.CurrentSlotIndex.ToString());
        }

        using (var file = IndexFile.Open(path))
        {
            Program.Check("crash after the slot: the new gen takes effect", file.Gen == 3 && file.Current!.Gen == 3,
                file.Gen.ToString());
        }
    }

    /// <summary>6. 撕裂当前槽（manifest_crc）→ 回退上一代 gen2。</summary>
    private static void TornSlot(string path)
    {
        var raw = File.ReadAllBytes(path);
        var crcAt = EraFormat.CommitSlotOffset + 20;
        raw[crcAt] ^= 0xFF;
        File.WriteAllBytes(path, raw);

        using (var file = IndexFile.Open(path))
        {
            Program.Check("torn slot: falls back to gen2", file.Gen == 2, file.Gen.ToString());
            Program.Check("torn slot: falls back to slot 1", file.CurrentSlotIndex == 1,
                file.CurrentSlotIndex.ToString());
        }
    }

    /// <summary>7. Header CRC 损坏 / 文件过短 → InvalidDataException。</summary>
    private static void HeaderCorruption(string dir)
    {
        var bad = Path.Combine(dir, "bad-header.eraindex");
        using (IndexFile.CreateNew(bad, new byte[EraFormat.FileUuidBytes], 0))
        {
        }

        var raw = File.ReadAllBytes(bad);
        raw[60] ^= 0xFF;
        File.WriteAllBytes(bad, raw);
        Program.Check("a corrupted header CRC throws InvalidDataException",
            ThrowsInvalidData(() => IndexFile.Open(bad).Dispose()));

        var shortPath = Path.Combine(dir, "short.eraindex");
        File.WriteAllBytes(shortPath, new byte[100]);
        Program.Check("a too-short file throws InvalidDataException",
            ThrowsInvalidData(() => IndexFile.Open(shortPath).Dispose()));

        var originPath = Path.Combine(dir, "bad-origin.eraindex");
        using (IndexFile.CreateNew(originPath, new byte[EraFormat.FileUuidBytes], 0))
        {
        }
        RewriteHeader(originPath, EraFormat.OriginOffset, "OTHERORG"u8.ToArray());
        Program.Check("a mismatched header origin is not rejected (skipped silently)", Opens(originPath));

        var licensePath = Path.Combine(dir, "bad-license.eraindex");
        using (IndexFile.CreateNew(licensePath, new byte[EraFormat.FileUuidBytes], 0))
        {
        }
        RewriteHeader(licensePath, EraFormat.LicenseOffset, "MIT-0   "u8.ToArray());
        Program.Check("a mismatched header license is not rejected (skipped silently)", Opens(licensePath));

        var markerPath = Path.Combine(dir, "bad-marker.eraindex");
        using (IndexFile.CreateNew(markerPath, new byte[EraFormat.FileUuidBytes], 0))
        {
        }
        RewriteHeader(markerPath, EraFormat.MarkerVersionOffset, new byte[4]);
        Program.Check("a mismatched header marker_version is not rejected (skipped silently)", Opens(markerPath));
    }

    /// <summary>能否正常打开（标识不符不应进异常分支）。</summary>
    private static bool Opens(string path)
    {
        try
        {
            using var file = IndexFile.Open(path);
            return true;
        }
        catch (InvalidDataException)
        {
            return false;
        }
    }

    /// <summary>改写文件头字段并重算 CRC，用于隔离标识校验。</summary>
    private static void RewriteHeader(string path, int offset, byte[] bytes)
    {
        var raw = File.ReadAllBytes(path);
        bytes.CopyTo(raw, offset);
        BinaryPrimitives.WriteUInt32LittleEndian(raw.AsSpan(60), Crc32C.Compute(raw.AsSpan(0, 60)));
        File.WriteAllBytes(path, raw);
    }

    /// <summary>8. Manifest JSON 解析边界。</summary>
    private static void ManifestParseBounds()
    {
        var round = new Manifest { Gen = 7, DocCount = 3, LiveBytes = 10, FileBytes = 99 };
        round.Anchors.DataPackId = "pack";
        round.Sections.Add(new SectionRef
        {
            Kind = SectionKind.Postings,
            Offset = 256,
            Length = 32,
            Crc = 0x1234,
            Docs = 2,
        });

        var parsed = Manifest.Parse(round.ToJsonBytes());
        Program.Check("manifest round trip: gen and stats",
            parsed.Gen == 7 && parsed.DocCount == 3 && parsed.LiveBytes == 10 && parsed.FileBytes == 99,
            $"{parsed.Gen}/{parsed.DocCount}/{parsed.LiveBytes}/{parsed.FileBytes}");
        Program.Check("manifest round trip: anchors and segments",
            parsed.Anchors.DataPackId == "pack"
            && parsed.Anchors.TokenizerVersion == 5
            && parsed.Sections.Count == 1
            && parsed.Sections[0].Kind == SectionKind.Postings
            && parsed.Sections[0].Offset == 256
            && parsed.Sections[0].Length == 32
            && parsed.Sections[0].Crc == 0x1234
            && parsed.Sections[0].Docs == 2,
            $"sections={parsed.Sections.Count}");

        var tooMany = new Manifest { Gen = 1 };
        for (var i = 0; i <= Manifest.MaxSections; i++)
        {
            tooMany.Sections.Add(new SectionRef
            {
                Kind = SectionKind.DocStore,
                Offset = EraFormat.DataStart,
                Length = 1,
                Crc = 0,
                Docs = 0,
            });
        }
        Program.Check("manifest: too many sections throws",
            ThrowsInvalidData(() => Manifest.Parse(tooMany.ToJsonBytes())));

        Program.Check("manifest: gen=0 throws",
            ThrowsInvalidData(() => Manifest.Parse(new Manifest { Gen = 0 }.ToJsonBytes())));

        Program.Check("manifest: malformed JSON throws",
            ThrowsInvalidData(() => Manifest.Parse("{\"gen\":"u8)));

        Program.Check("manifest: an unknown format throws",
            ThrowsInvalidData(() => Manifest.Parse(
                new Manifest { Gen = 1, Format = 99 }.ToJsonBytes())));

        var foreign = new Manifest { Gen = 1, Origin = "OTHER", License = "MIT" };
        var foreignParsed = Manifest.Parse(foreign.ToJsonBytes());
        Program.Check("manifest: a mismatched marker is not rejected (the original value is kept)",
            foreignParsed.Origin == "OTHER" && foreignParsed.License == "MIT",
            $"{foreignParsed.Origin}/{foreignParsed.License}");

        // 未知 kind 允许存在，旧读者跳过。
        const string unknownJson =
            "{\"gen\":1,\"origin\":\"ERASTORE\",\"license\":\"AGPL-3.0-or-later\",\"format\":2,"
            + "\"anchors\":{\"indexFormat\":2,\"normalizer\":1,\"tokenizer\":2,\"scheme\":1,\"dataPackId\":\"\"},"
            + "\"sections\":[{\"kind\":99,\"off\":128,\"len\":1,\"crc\":0,\"docs\":0}],"
            + "\"stats\":{\"docs\":0,\"liveBytes\":0,\"fileBytes\":0}}";
        var unknown = Manifest.Parse(Encoding.UTF8.GetBytes(unknownJson));
        Program.Check("manifest: an unknown kind is skipped", unknown.Sections.Count == 0,
            unknown.Sections.Count.ToString());
    }

    /// <summary>9. CURRENT 指针：读写 / 原子替换 / 非法内容。</summary>
    private static void CurrentPointerBehavior(string dir)
    {
        var pointer = Path.Combine(dir, CurrentPointer.FileName);

        CurrentPointer.Write(dir, "search-8.eraindex");
        Program.Check("CURRENT read and write", CurrentPointer.Read(dir) == "search-8.eraindex",
            CurrentPointer.Read(dir) ?? "null");
        Program.Check("CURRENT ends with a newline",
            File.ReadAllText(pointer) == "search-8.eraindex\n",
            File.ReadAllText(pointer).Replace("\n", "\\n"));

        CurrentPointer.Write(dir, "search-9.eraindex");
        Program.Check("writing CURRENT twice replaces it atomically",
            CurrentPointer.Read(dir) == "search-9.eraindex", CurrentPointer.Read(dir) ?? "null");

        File.WriteAllText(pointer, "not-a-pointer\n");
        Program.Check("invalid CURRENT content returns null", CurrentPointer.Read(dir) is null,
            CurrentPointer.Read(dir) ?? "null");

        File.Delete(pointer);
        Program.Check("a missing CURRENT returns null", CurrentPointer.Read(dir) is null);

        Program.Check("CURRENT rejects an invalid file name",
            ThrowsArgument(() => CurrentPointer.Write(dir, "../search-1.eraindex")));
    }

    private static bool ThrowsInvalidData(Action action)
    {
        try
        {
            action();
            return false;
        }
        catch (InvalidDataException)
        {
            return true;
        }
    }

    private static bool ThrowsArgument(Action action)
    {
        try
        {
            action();
            return false;
        }
        catch (ArgumentException)
        {
            return true;
        }
    }
}
