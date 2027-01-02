// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraStore 格式与标识方案：原创，AGPL-3.0-or-later；再分发须遵守 AGPL（保留声明 / 标明修改 / 提供源码）。

using System.Buffers;
using System.Buffers.Binary;
using System.Text;
using System.Text.Json;

namespace Archoera.Indexer.EraStore;

/// <summary>
/// EraStore 文件头快照（<c>header</c> 子命令）。
///
/// <para>
/// 只读展示 Header 字段，**不参与打开判定**：标识缺失 / 不符时默认静默跳过；
/// 仅当显式传 <c>--check-license</c> 才计算 <see cref="IdentityOk"/> 并给出警告，
/// 且不改变退出码、不拒绝读取。这样标识只作溯源与诊断，不构成 AGPL 之外的额外限制。
/// </para>
/// </summary>
internal sealed class HeaderSnapshot
{
    public string Path = "";
    public ushort Format;
    public ushort Flags;
    public ushort HeaderSize;
    public ushort Reserved;
    public string FileUuid = "";
    public ulong CreatedMs;
    public string Origin = "";
    public string License = "";
    public uint MarkerVersion;
    public uint HeaderCrc;
    public bool CrcOk;

    /// <summary>文件头标识是否与当前实现一致（仅展示 / 显式检查用）。</summary>
    public bool IdentityOk =>
        Origin == EraFormat.OriginMarker
        && License == EraFormat.LicenseMarker
        && MarkerVersion == EraFormat.MarkerVersion;

    /// <summary>标识不符时的提示文案（不用于错误码）。</summary>
    public const string IdentityWarning =
        "index header is missing or does not match the EraStore / AGPL-3.0 identity (it may be re-branded or stripped); "
        + "this hint is provenance diagnostics only and does not affect reading";

    /// <summary>序列化为单行 UTF-8 JSON；<paramref name="checkLicense"/> 为 true 时附标识检查结果。</summary>
    public byte[] ToJson(bool checkLicense)
    {
        var buffer = new ArrayBufferWriter<byte>(256);
        using (var w = new Utf8JsonWriter(buffer, new JsonWriterOptions { Indented = false }))
        {
            w.WriteStartObject();
            w.WriteString("path", Path);
            w.WriteNumber("format", Format);
            w.WriteNumber("flags", Flags);
            w.WriteNumber("headerSize", HeaderSize);
            w.WriteNumber("reserved", Reserved);
            w.WriteString("fileUuid", FileUuid);
            w.WriteNumber("createdMs", CreatedMs);
            w.WriteString("origin", Origin);
            w.WriteString("license", License);
            w.WriteNumber("markerVersion", MarkerVersion);
            w.WriteNumber("crc", HeaderCrc);
            w.WriteBoolean("crcOk", CrcOk);
            if (checkLicense)
            {
                w.WriteBoolean("licenseOk", IdentityOk);
                if (!IdentityOk) w.WriteString("licenseWarning", IdentityWarning);
            }
            w.WriteEndObject();
        }
        return buffer.WrittenSpan.ToArray();
    }
}

/// <summary>读取 EraStore Header（只读取 64 字节，不解提交槽 / Manifest）。</summary>
internal static class HeaderInspector
{
    /// <summary>接受目录（经 <c>CURRENT</c> 解析）或 <c>.eraindex</c> 文件路径。</summary>
    public static HeaderSnapshot Read(string indexPath)
    {
        var path = IndexPaths.Resolve(indexPath);
        using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
        var header = new byte[EraFormat.HeaderSize];
        stream.ReadExactly(header);

        return new HeaderSnapshot
        {
            Path = path,
            Format = BinaryPrimitives.ReadUInt16LittleEndian(header.AsSpan(8)),
            Flags = BinaryPrimitives.ReadUInt16LittleEndian(header.AsSpan(10)),
            HeaderSize = BinaryPrimitives.ReadUInt16LittleEndian(header.AsSpan(12)),
            Reserved = BinaryPrimitives.ReadUInt16LittleEndian(header.AsSpan(14)),
            FileUuid = Convert.ToHexString(header.AsSpan(16, EraFormat.FileUuidBytes)).ToLowerInvariant(),
            CreatedMs = BinaryPrimitives.ReadUInt64LittleEndian(header.AsSpan(32)),
            Origin = ReadAscii(header.AsSpan(EraFormat.OriginOffset, EraFormat.OriginMarker.Length)),
            License = ReadAscii(header.AsSpan(EraFormat.LicenseOffset, EraFormat.LicenseMarker.Length)),
            MarkerVersion = BinaryPrimitives.ReadUInt32LittleEndian(
                header.AsSpan(EraFormat.MarkerVersionOffset)),
            HeaderCrc = BinaryPrimitives.ReadUInt32LittleEndian(header.AsSpan(60)),
            CrcOk = BinaryPrimitives.ReadUInt32LittleEndian(header.AsSpan(60))
                == Crc32C.Compute(header.AsSpan(0, 60)),
        };
    }

    /// <summary>ASCII 解码并去掉尾部 NUL（未标记的旧文件显示为空串）。</summary>
    private static string ReadAscii(ReadOnlySpan<byte> bytes)
    {
        var end = bytes.IndexOf((byte)0);
        if (end < 0) end = bytes.Length;
        return Encoding.ASCII.GetString(bytes[..end]);
    }
}