using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace VoipRecorder.Core.Transcript;

[JsonConverter(typeof(JsonStringEnumConverter))]
public enum TranscriptSpeaker
{
    Local,
    Remote,
    Mixed
}

public static class TranscriptSpeakerExtensions
{
    public static string ToDisplayName(this TranscriptSpeaker speaker) => speaker switch
    {
        TranscriptSpeaker.Local => "我",
        TranscriptSpeaker.Remote => "對方",
        TranscriptSpeaker.Mixed => "對話",
        _ => speaker.ToString()
    };

    public static int SortOrder(this TranscriptSpeaker speaker) => speaker switch
    {
        TranscriptSpeaker.Local => 0,
        TranscriptSpeaker.Remote => 1,
        TranscriptSpeaker.Mixed => 2,
        _ => 3
    };
}

public sealed record TranscriptSegment
{
    [JsonConstructor]
    public TranscriptSegment(
        Guid id,
        TranscriptSpeaker speaker,
        double startSeconds,
        double endSeconds,
        string text)
    {
        Id = id;
        Speaker = speaker;
        StartSeconds = Math.Max(0, startSeconds);
        EndSeconds = Math.Max(StartSeconds, endSeconds);
        Text = text;
    }

    public TranscriptSegment(TranscriptSpeaker speaker, double startSeconds, double endSeconds, string text)
        : this(Guid.NewGuid(), speaker, startSeconds, endSeconds, text)
    {
    }

    public Guid Id { get; init; }
    public TranscriptSpeaker Speaker { get; init; }
    public double StartSeconds { get; init; }
    public double EndSeconds { get; init; }
    public string Text { get; init; }
}

public sealed record CallTranscript(
    string AudioFilename,
    string LanguageIdentifier,
    DateTimeOffset CreatedAt,
    IReadOnlyList<TranscriptSegment> Segments
)
{
    public static IReadOnlyList<TranscriptSegment> Merge(IEnumerable<TranscriptSegment> segments)
    {
        return segments
            .Where(s => !string.IsNullOrWhiteSpace(s.Text))
            .Select(s => s with
            {
                StartSeconds = Math.Max(0, s.StartSeconds),
                EndSeconds = Math.Max(Math.Max(0, s.StartSeconds), s.EndSeconds),
                Text = s.Text.Trim()
            })
            .OrderBy(s => s.StartSeconds)
            .ThenBy(s => s.EndSeconds)
            .ThenBy(s => s.Speaker.SortOrder())
            .ToList();
    }

    public string ToMarkdown()
    {
        var sb = new StringBuilder();
        sb.AppendLine($"# 通話逐字稿 — {AudioFilename}");
        sb.AppendLine();
        sb.AppendLine($"- 語言：`{LanguageIdentifier}`");
        sb.AppendLine($"- 產生時間：{CreatedAt.LocalDateTime.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture)}");
        sb.AppendLine($"- 段落數：{Segments.Count}");
        sb.AppendLine();

        if (Segments.Count == 0)
        {
            sb.AppendLine("_（未偵測到語音內容）_");
        }
        else
        {
            foreach (var seg in Segments)
            {
                sb.AppendLine($"[{FormatHms(seg.StartSeconds)}] **{seg.Speaker.ToDisplayName()}**：{seg.Text}");
            }
        }

        return sb.ToString();
    }

    public string ToPlainText()
    {
        return string.Join(
            Environment.NewLine,
            Segments.Select(seg => $"[{FormatHms(seg.StartSeconds)}] {seg.Speaker.ToDisplayName()}: {seg.Text}")
        );
    }

    public string ToSrt()
    {
        if (Segments.Count == 0)
        {
            return string.Empty;
        }

        var blocks = new List<string>(Segments.Count);
        for (var i = 0; i < Segments.Count; i++)
        {
            var seg = Segments[i];
            var end = Math.Max(seg.EndSeconds, seg.StartSeconds + 0.5);
            blocks.Add(string.Join("\n",
                (i + 1).ToString(CultureInfo.InvariantCulture),
                $"{FormatSrtTime(seg.StartSeconds)} --> {FormatSrtTime(end)}",
                $"[{seg.Speaker.ToDisplayName()}] {seg.Text}"));
        }

        return string.Join("\n\n", blocks) + "\n";
    }

    public static string FormatHms(double seconds)
    {
        var total = Math.Max(0, (int)Math.Floor(seconds));
        var h = total / 3600;
        var m = (total % 3600) / 60;
        var s = total % 60;
        return string.Create(CultureInfo.InvariantCulture, $"{h:D2}:{m:D2}:{s:D2}");
    }

    public static string FormatSrtTime(double seconds)
    {
        var clampedMs = Math.Max(0, (long)Math.Round(seconds * 1000.0));
        var ms = clampedMs % 1000;
        var totalSeconds = clampedMs / 1000;
        var s = totalSeconds % 60;
        var m = (totalSeconds / 60) % 60;
        var h = totalSeconds / 3600;
        return string.Create(CultureInfo.InvariantCulture, $"{h:D2}:{m:D2}:{s:D2},{ms:D3}");
    }
}

public static class TranscriptStorage
{
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        WriteIndented = true
    };

    public static string GetJsonPath(string audioPath) => ReplaceExtension(audioPath, ".transcript.json");
    public static string GetMarkdownPath(string audioPath) => ReplaceExtension(audioPath, ".md");
    public static string GetSrtPath(string audioPath) => ReplaceExtension(audioPath, ".srt");

    public static void Save(CallTranscript transcript, string audioPath)
    {
        var json = JsonSerializer.Serialize(transcript, JsonOptions);
        File.WriteAllText(GetJsonPath(audioPath), json, Encoding.UTF8);
        File.WriteAllText(GetMarkdownPath(audioPath), transcript.ToMarkdown(), Encoding.UTF8);
    }

    public static CallTranscript? Load(string audioPath)
    {
        var jsonPath = GetJsonPath(audioPath);
        if (!File.Exists(jsonPath))
        {
            return null;
        }

        try
        {
            var json = File.ReadAllText(jsonPath, Encoding.UTF8);
            return JsonSerializer.Deserialize<CallTranscript>(json, JsonOptions);
        }
        catch
        {
            return null;
        }
    }

    public static string ExportSrt(CallTranscript transcript, string audioPath)
    {
        var srtPath = GetSrtPath(audioPath);
        File.WriteAllText(srtPath, transcript.ToSrt(), Encoding.UTF8);
        return srtPath;
    }

    public static void DeleteSidecars(string audioPath)
    {
        foreach (var path in new[] { GetJsonPath(audioPath), GetMarkdownPath(audioPath), GetSrtPath(audioPath) })
        {
            if (File.Exists(path))
            {
                try { File.Delete(path); } catch { }
            }
        }
    }

    private static string ReplaceExtension(string filePath, string newSuffix)
    {
        var dir = Path.GetDirectoryName(filePath) ?? string.Empty;
        var stem = Path.GetFileNameWithoutExtension(filePath);
        return Path.Combine(dir, stem + newSuffix);
    }
}
