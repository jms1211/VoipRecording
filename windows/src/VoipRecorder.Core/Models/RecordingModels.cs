using System.Text.Json.Serialization;

namespace VoipRecorder.Core.Models;

/// <summary>
/// A running process capable of audio I/O on Windows.
/// </summary>
public sealed record AudioProcessInfo(
    int Pid,
    string Name,
    string ExecutableName,
    bool IsRunning,
    bool IsRunningInput,
    bool IsRunningOutput
)
{
    public bool IsLineProcess => IsLineExecutable(ExecutableName) || IsLineExecutable(Name);

    public static bool IsLineExecutable(string? nameOrExe)
    {
        if (string.IsNullOrWhiteSpace(nameOrExe))
        {
            return false;
        }

        var normalized = Path.GetFileNameWithoutExtension(nameOrExe).Trim();
        return normalized.Equals("LINE", StringComparison.OrdinalIgnoreCase)
            || normalized.Equals("LineCall", StringComparison.OrdinalIgnoreCase)
            || normalized.StartsWith("LINE.", StringComparison.OrdinalIgnoreCase);
    }
}

public enum RecordingTargetKind
{
    Line,
    Process,
    SystemAudio
}

public sealed record RecordingTarget(
    RecordingTargetKind Kind,
    AudioProcessInfo? Process = null
)
{
    public static RecordingTarget Line { get; } = new(RecordingTargetKind.Line);
    public static RecordingTarget SystemAudio { get; } = new(RecordingTargetKind.SystemAudio);
    public static RecordingTarget ForProcess(AudioProcessInfo process) => new(RecordingTargetKind.Process, process);

    public string DisplayName => Kind switch
    {
        RecordingTargetKind.Line => "LINE (LINE.exe)",
        RecordingTargetKind.Process when Process is not null => $"{Process.Name} (PID {Process.Pid})",
        _ => "全部系統音訊（排除本程式）"
    };

    public string FilePrefix => Kind switch
    {
        RecordingTargetKind.Line => "LINE",
        RecordingTargetKind.Process when Process is not null => Sanitize(Process.Name),
        _ => "SystemAudio"
    };

    private static string Sanitize(string name)
    {
        var invalid = Path.GetInvalidFileNameChars();
        var cleaned = new string(name.Select(ch => invalid.Contains(ch) ? '_' : ch).ToArray()).Replace(' ', '_');
        return string.IsNullOrWhiteSpace(cleaned) ? "App" : cleaned;
    }
}

public enum RecordingChannelMode
{
    DualChannelStereo,
    MixedMono
}

public enum RecordingFileFormat
{
    M4a,
    Wav
}

public enum WhisperModelSize
{
    Tiny,
    Base,
    Small,
    LargeV3Turbo
}

public enum TranscriptLanguage
{
    Zh,
    En,
    Ja,
    Auto
}

public static class TranscriptLanguageExtensions
{
    public static string ToWhisperCode(this TranscriptLanguage language) => language switch
    {
        TranscriptLanguage.Zh => "zh",
        TranscriptLanguage.En => "en",
        TranscriptLanguage.Ja => "ja",
        TranscriptLanguage.Auto => "auto",
        _ => "zh"
    };

    public static string ToDisplayName(this TranscriptLanguage language) => language switch
    {
        TranscriptLanguage.Zh => "中文 (繁/簡)",
        TranscriptLanguage.En => "English",
        TranscriptLanguage.Ja => "日本語",
        TranscriptLanguage.Auto => "自動偵測",
        _ => "中文"
    };

    public static string ToDisplayName(this WhisperModelSize size) => size switch
    {
        WhisperModelSize.Tiny => "Whisper Tiny (~75 MB, 最快)",
        WhisperModelSize.Base => "Whisper Base (~142 MB, 預設平衡)",
        WhisperModelSize.Small => "Whisper Small (~466 MB, 較準確)",
        WhisperModelSize.LargeV3Turbo => "Whisper Large-v3-Turbo (~1.5 GB, 最高準確率)",
        _ => size.ToString()
    };
}

public sealed record RecordingConfiguration
{
    public RecordingTarget Target { get; init; } = RecordingTarget.Line;
    public RecordingChannelMode ChannelMode { get; init; } = RecordingChannelMode.DualChannelStereo;
    public RecordingFileFormat FileFormat { get; init; } = RecordingFileFormat.M4a;
    public bool IncludeMicrophone { get; init; } = true;
    public string OutputDirectory { get; init; } = DefaultOutputDirectory;
    public bool AutoRecordOnLineCall { get; init; } = false;
    public TranscriptLanguage TranscriptLanguage { get; init; } = TranscriptLanguage.Zh;
    public WhisperModelSize WhisperModel { get; init; } = WhisperModelSize.Base;
    public bool AutoTranscribeAfterRecording { get; init; } = false;

    public static string DefaultOutputDirectory =>
        Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments),
            "LineVoIPRecordings"
        );
}

public readonly record struct AudioLevels(float LocalMic, float RemoteAudio);

public sealed record RecordingItem(
    string FilePath,
    string FileName,
    DateTimeOffset CreatedAt,
    TimeSpan Duration,
    long FileSizeBytes,
    bool HasTranscript
);

[JsonConverter(typeof(JsonStringEnumConverter))]
public enum LineCallStateKind
{
    NotRunning,
    Idle,
    InCall
}

public sealed record LineCallStatus(LineCallStateKind Kind, int ProcessCount = 0)
{
    public static LineCallStatus NotRunning { get; } = new(LineCallStateKind.NotRunning);
    public static LineCallStatus Idle { get; } = new(LineCallStateKind.Idle);
    public static LineCallStatus InCall(int count) => new(LineCallStateKind.InCall, count);

    public string DisplayName => Kind switch
    {
        LineCallStateKind.NotRunning => "LINE 未啟動",
        LineCallStateKind.Idle => "LINE 待機中",
        LineCallStateKind.InCall => "LINE 通話中",
        _ => ""
    };
}
