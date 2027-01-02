// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.IO;
using Archoera.Lyrics;
using TagLibFile = TagLib.File;

namespace Archoera.Scanner;

public sealed partial class ScannerEngine
{
    /// <summary>
    /// 把 <c>.lrc</c> 侧车**原始文本** + 锚点写入 <see cref="TrackMetadata"/>。
    ///
    /// 存原始文本（含时间轴 / 标签）：播放侧可直接按 LRC 解析，索引器经共享
    /// <see cref="LrcReader.FromRawTexts"/> 拆「原文 / 译文 / 音译」三层——两侧同一份实现。
    /// 无侧车时三层为 <c>null</c>，但 <c>LrcChecked=1</c> 表示「已探测且确实没有」，
    /// 存量库据此区分「没探过」与「探过没有」。
    /// </summary>
    private static void ApplySidecarTexts(TrackMetadata track, LrcReader.Sidecars sidecars)
    {
        track.LyricsLrc = sidecars.Main is null ? null : LrcReader.TryDecode(sidecars.Main);
        track.LyricsLrcTrans = sidecars.Trans is null ? null : LrcReader.TryDecode(sidecars.Trans);
        track.LyricsLrcRomaji = sidecars.Romaji is null ? null : LrcReader.TryDecode(sidecars.Romaji);
        track.LrcMtime = sidecars.Mtime;
        track.LrcSize = sidecars.Size;
        track.LrcChecked = 1;
    }

    /// <summary>
    /// 解析单个音频文件。
    ///
    /// [failReason]：失败原因（写入 _scanner_errors）；成功返回非 null 时为 null。
    /// 明确区分的原因：`bad_size`（空/超大）、`taglib_error`（TagLib 打不开）、
    /// `empty_audio`（有体积但无实际音频内容，疑似伪造/空壳）。
    /// </summary>
    private TrackMetadata? ParseFile(string filePath, out string? failReason)
    {
        failReason = null;
        var info = SafeFileInfo(filePath);
        if (info == null || !info.Exists) return null;

        // 安全预检：跳过空文件 / 超大文件
        if (info.Length == 0 || info.Length > _maxFileSizeBytes)
        {
            LogWarn($"skip abnormal file {filePath}: size={info.Length}");
            failReason = "bad_size";
            return null;
        }

        var id = Md5Hex(filePath);

        // 优先自研内核元数据快路径（结构化 C ABI，无 JSON，不解码 PCM）；
        // 内核不可用 / 不支持该格式 / 打开失败 → 回退 TagLibSharp。
        TrackMetadata? track = null;
        if (KernelMetadata.Supported(filePath))
        {
            var km = KernelMetadata.TryOpen(filePath);
            if (km != null) track = FromKernel(km, filePath, info, id);
        }

        // 内核未接管、或未取到有效时长（疑似空壳/伪造）→ 用 TagLib 复核后再判定；
        // 内核时长缺失但 TagLib 拿到时长时以 TagLib 为准（避免误杀合法文件）。
        if (track == null || track.Duration <= 0)
        {
            var tagTrack = ParseWithTagLib(filePath, info, id, out var tagReason);
            if (tagTrack != null && tagTrack.Duration > 0)
                track = tagTrack;
            else if (track == null)
            {
                failReason = tagReason;
                return null;
            }
        }

        if (track == null) return null;

        // 内容有效性校验：文件有体积但**无实际音频内容**（时长为 0）→ 拒绝入库。
        // 记入 _scanner_errors（reason=empty_audio），达到隔离阈值后移入 quarantine，
        // 防止伪造/空壳音频（如仅有容器头、无音频帧）污染曲库。
        if (track.Duration <= 0)
        {
            LogWarn($"skip file without actual audio content (likely fake/empty shell): {filePath} " +
                    $"(size={info.Length}, codec={track.Codec ?? "?"})");
            failReason = "empty_audio";
            return null;
        }

        // 可选：离线 EBU R128 响度分析（--analyze-loudness，默认关闭）。
        // 内核不可用 / 未接管格式 / 测量无效（静音等）→ 不写列（保持 NULL）。
        if (_analyzeLoudness)
        {
            var loud = KernelLoudness.TryMeasure(filePath);
            if (loud is { Valid: true } r)
            {
                track.LoudnessLufs = r.IntegratedLufs;
                track.LoudnessPeak = r.Peak;
            }
        }
        return track;
    }

    /// <summary>
    /// TagLibSharp 解析路径（内核未接管，或作为空壳文件的复核回退）。
    /// [failReason] 在 TagLib 打开异常时给出 `taglib_error`。
    /// </summary>
    private TrackMetadata? ParseWithTagLib(string filePath, FileInfo info, string id,
                                           out string? failReason)
    {
        failReason = null;
        TagLibFile tag;
        try
        {
            tag = TagLibFile.Create(filePath);
        }
        catch (Exception ex)
        {
            LogWarn($"parse failed {filePath}: {ex.Message}");
            failReason = "taglib_error";
            return null;
        }

        var props = tag.Properties;
        var audioProps = props.AudioSampleRate > 0 ? props : null;

        // 标题
        var title = string.IsNullOrWhiteSpace(tag.Tag.Title)
            ? Path.GetFileNameWithoutExtension(filePath)
            : tag.Tag.Title;

        // 歌手
        var artists = tag.Tag.Performers?
            .Where(n => !string.IsNullOrWhiteSpace(n))
            .Select(n => new ArtistRef { Name = n })
            .ToList();
        if (artists == null || artists.Count == 0)
            artists = new List<ArtistRef> { new() { Name = "未知歌手" } };

        // 专辑
        AlbumRef? album = null;
        if (!string.IsNullOrWhiteSpace(tag.Tag.Album))
        {
            album = new AlbumRef
            {
                Name = tag.Tag.Album,
                Year = tag.Tag.Year > 0 ? (int?)tag.Tag.Year : null,
                Artist = tag.Tag.Performers?.FirstOrDefault(),
            };
        }

        // 时长（毫秒）
        var duration = (long)Math.Round(tag.Properties.Duration.TotalMilliseconds);

        // 封面（统一写 ${id}.img，与 TS 层 serveTrackCover 读取路径一致）
        string? cover = null;
        var pictures = tag.Tag.Pictures;
        if (pictures != null && pictures.Length > 0)
            cover = TryWriteCover(pictures[0].Data.Data, id);

        // 歌词（TagLibSharp 2.3.0 中 Tag.Lyrics 是 string，不是 string[]）
        var lyricsRaw = tag.Tag.Lyrics;
        string? lyrics = string.IsNullOrWhiteSpace(lyricsRaw) ? null : lyricsRaw.Trim();

        // 编解码信息
        var codec = audioProps?.Description;
        var sampleRate = audioProps?.AudioSampleRate > 0 ? audioProps?.AudioSampleRate : null;
        var bitRate = audioProps?.AudioBitrate > 0 ? audioProps?.AudioBitrate : null;
        var channels = audioProps?.AudioChannels > 0 ? audioProps?.AudioChannels : null;
        var bitsPerSample = audioProps?.BitsPerSample > 0 ? audioProps?.BitsPerSample : null;

        return new TrackMetadata
        {
            Id = id,
            Path = filePath,
            Title = title,
            Track = tag.Tag.Track > 0 ? (int?)tag.Tag.Track : null,
            Artists = artists,
            Album = album,
            Duration = duration,
            Cover = cover,
            Codec = codec,
            SampleRate = sampleRate,
            BitRate = bitRate,
            Channels = channels,
            BitsPerSample = bitsPerSample,
            FileSize = info.Length,
            Mtime = ToUnixMs(info.LastWriteTimeUtc),
            Ctime = ToUnixMs(info.CreationTimeUtc),
            Lyrics = lyrics,
        };
    }

    /// <summary>
    /// 由自研内核元数据（zk_metadata_*，无 JSON）构造 TrackMetadata。
    /// 标准字段缺失时用同名标签兜底；与 TagLib 路径产出语义对齐。
    /// </summary>
    private TrackMetadata? FromKernel(KernelMetadata.Meta m, string filePath,
                                      FileInfo info, string id)
    {
        var title = string.IsNullOrWhiteSpace(m.Title)
            ? Path.GetFileNameWithoutExtension(filePath)
            : m.Title;

        var artistName = !string.IsNullOrWhiteSpace(m.Artist)
            ? m.Artist
            : FirstNonEmpty(m.Tag("artist"), m.Tag("albumartist"));
        var artists = new List<ArtistRef>();
        if (!string.IsNullOrWhiteSpace(artistName))
        {
            foreach (var n in artistName!.Split(
                         new[] { ';', '/', '\u3001' },
                         StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
            {
                artists.Add(new ArtistRef { Name = n });
            }
        }
        if (artists.Count == 0) artists.Add(new ArtistRef { Name = "未知歌手" });

        AlbumRef? album = null;
        if (!string.IsNullOrWhiteSpace(m.Album))
        {
            album = new AlbumRef
            {
                Name = m.Album!,
                Year = ParseYear(m.Date) ?? ParseYear(m.Tag("date")),
                Artist = artists[0].Name,
            };
        }

        var duration = m.DurationUs > 0 ? (long)Math.Round(m.DurationUs / 1000.0) : 0;

        var cover = m.Cover is { Length: > 0 } ? TryWriteCover(m.Cover, id) : null;

        var lyrics = FirstNonEmpty(m.Tag("lyrics"), m.Tag("unsyncedlyrics"),
                                   m.Tag("unsynchronisedlyrics"));
        if (!string.IsNullOrWhiteSpace(lyrics)) lyrics = lyrics!.Trim();

        return new TrackMetadata
        {
            Id = id,
            Path = filePath,
            Title = title!,
            Track = ParseInt(m.Tag("tracknumber")) ?? ParseInt(m.Tag("track")),
            Artists = artists,
            Album = album,
            Duration = duration,
            Cover = cover,
            Codec = m.Codec,
            SampleRate = m.SampleRate > 0 ? m.SampleRate : null,
            BitRate = null,
            Channels = m.Channels > 0 ? m.Channels : null,
            BitsPerSample = m.BitsPerSample > 0 ? m.BitsPerSample : null,
            FileSize = info.Length,
            Mtime = ToUnixMs(info.LastWriteTimeUtc),
            Ctime = ToUnixMs(info.CreationTimeUtc),
            Lyrics = lyrics,
        };
    }

    /// <summary>封面统一写 ${id}.img（与 TS 层 serveTrackCover 读取路径一致）。</summary>
    private string? TryWriteCover(byte[] data, string id)
    {
        try
        {
            Directory.CreateDirectory(_coverCacheDir);
            var coverPath = Path.Combine(_coverCacheDir, $"{id}.img");
            File.WriteAllBytes(coverPath, data);
            return $"/api/music/cover/{id}";
        }
        catch (Exception ex)
        {
            LogWarn($"write artwork failed {id}: {ex.Message}");
            return null;
        }
    }
}
