using NAudio.Wave;
using VoipRecorder.Core.Audio;
using VoipRecorder.Core.Models;
using VoipRecorder.Core.Transcript;
using Whisper.net;
using Whisper.net.Ggml;

namespace VoipRecorder.Windows.Transcript;

/// <summary>
/// Offline speech-to-text transcription using <c>Whisper.net</c> (<c>whisper.cpp</c>).
/// Automatically downloads the selected GGML model on first use and splits stereo recordings
/// into Local ("我") and Remote ("對方") tracks before merging chronologically.
/// </summary>
public sealed class WhisperTranscriberService
{
    public static string ModelsDirectory =>
        Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "LineVoIPRecorder",
            "Models"
        );

    public async Task<CallTranscript> TranscribeAsync(
        string audioPath,
        TranscriptLanguage language,
        WhisperModelSize modelSize,
        Action<string>? onStatus = null,
        CancellationToken cancellationToken = default)
    {
        if (!File.Exists(audioPath))
        {
            throw new FileNotFoundException("找不到錄音檔案。", audioPath);
        }

        var modelPath = await EnsureModelDownloadedAsync(modelSize, onStatus, cancellationToken);

        onStatus?.Invoke("正在分離雙聲道音軌並重取樣至 16 kHz...");
        var tracks = DecodeAndSplitTo16kHz(audioPath);
        var activeTracks = tracks.Where(t => t.HasSignal && t.Samples16kHz.Length > 0).ToList();

        var collectedSegments = new List<TranscriptSegment>();
        if (activeTracks.Count > 0)
        {
            using var whisperFactory = WhisperFactory.FromPath(modelPath);
            var builder = whisperFactory.CreateBuilder()
                .WithLanguage(language.ToWhisperCode());

            await using var processor = builder.Build();

            foreach (var track in activeTracks)
            {
                cancellationToken.ThrowIfCancellationRequested();
                onStatus?.Invoke($"正在離線轉錄「{track.Speaker.ToDisplayName()}」音軌（{modelSize}）...");

                await foreach (var segment in processor.ProcessAsync(track.Samples16kHz, cancellationToken))
                {
                    var text = segment.Text?.Trim();
                    if (string.IsNullOrWhiteSpace(text))
                    {
                        continue;
                    }

                    collectedSegments.Add(new TranscriptSegment(
                        speaker: track.Speaker,
                        startSeconds: segment.Start.TotalSeconds,
                        endSeconds: segment.End.TotalSeconds,
                        text: text
                    ));
                }
            }
        }

        var merged = CallTranscript.Merge(collectedSegments);
        var transcript = new CallTranscript(
            AudioFilename: Path.GetFileName(audioPath),
            LanguageIdentifier: language.ToWhisperCode(),
            CreatedAt: DateTimeOffset.Now,
            Segments: merged
        );

        TranscriptStorage.Save(transcript, audioPath);
        return transcript;
    }

    private static async Task<string> EnsureModelDownloadedAsync(
        WhisperModelSize size,
        Action<string>? onStatus,
        CancellationToken cancellationToken)
    {
        Directory.CreateDirectory(ModelsDirectory);
        var (ggmlType, filename) = size switch
        {
            WhisperModelSize.Tiny => (GgmlType.Tiny, "ggml-tiny.bin"),
            WhisperModelSize.Base => (GgmlType.Base, "ggml-base.bin"),
            WhisperModelSize.Small => (GgmlType.Small, "ggml-small.bin"),
            WhisperModelSize.LargeV3Turbo => (GgmlType.LargeV3Turbo, "ggml-large-v3-turbo.bin"),
            _ => (GgmlType.Base, "ggml-base.bin")
        };

        var modelPath = Path.Combine(ModelsDirectory, filename);
        if (File.Exists(modelPath) && new FileInfo(modelPath).Length > 1_000_000)
        {
            return modelPath;
        }

        onStatus?.Invoke($"首次使用需下載 {size.ToDisplayName()} 模型，請稍候...");
        var tempPath = modelPath + ".downloading";
        try
        {
            await using var modelStream = await WhisperGgmlDownloader.GetGgmlModelAsync(ggmlType, QuantizationType.NoQuantization, cancellationToken);
            await using var fileWriter = new FileStream(tempPath, FileMode.Create, FileAccess.Write, FileShare.None);
            await modelStream.CopyToAsync(fileWriter, cancellationToken);
            await fileWriter.FlushAsync(cancellationToken);
        }
        catch
        {
            if (File.Exists(tempPath))
            {
                try { File.Delete(tempPath); } catch { }
            }
            throw;
        }

        File.Move(tempPath, modelPath, overwrite: true);
        return modelPath;
    }

    private static List<SplitAudioTrack> DecodeAndSplitTo16kHz(string audioPath)
    {
        if (Path.GetExtension(audioPath).Equals(".wav", StringComparison.OrdinalIgnoreCase))
        {
            return AudioChannelSplitter.SplitWavTo16kHzMono(audioPath);
        }

        // Decode M4A / AAC using Windows Media Foundation into float PCM
        using var reader = new MediaFoundationReader(audioPath);
        var sampleProvider = reader.ToSampleProvider();
        var channels = sampleProvider.WaveFormat.Channels;
        var sampleRate = sampleProvider.WaveFormat.SampleRate;

        var leftSamples = new List<float>();
        var rightSamples = new List<float>();
        var buffer = new float[8192 * channels];
        var leftPeak = 0f;
        var rightPeak = 0f;

        while (true)
        {
            var read = sampleProvider.Read(buffer, 0, buffer.Length);
            if (read <= 0)
            {
                break;
            }

            if (channels == 1)
            {
                for (var i = 0; i < read; i++)
                {
                    var s = buffer[i];
                    leftSamples.Add(s);
                    var abs = MathF.Abs(s);
                    if (abs > leftPeak) leftPeak = abs;
                }
            }
            else
            {
                var frames = read / channels;
                for (var i = 0; i < frames; i++)
                {
                    var l = buffer[i * channels];
                    var r = buffer[i * channels + 1];
                    leftSamples.Add(l);
                    rightSamples.Add(r);

                    var absL = MathF.Abs(l);
                    var absR = MathF.Abs(r);
                    if (absL > leftPeak) leftPeak = absL;
                    if (absR > rightPeak) rightPeak = absR;
                }
            }
        }

        const float threshold = 0.001f;
        if (channels == 1)
        {
            var resampler = new LinearPcmResampler(sampleRate, 16_000, 1);
            return new List<SplitAudioTrack>
            {
                new(TranscriptSpeaker.Mixed, resampler.ProcessInterleaved(leftSamples.ToArray()), leftPeak > threshold)
            };
        }

        var leftResampler = new LinearPcmResampler(sampleRate, 16_000, 1);
        var rightResampler = new LinearPcmResampler(sampleRate, 16_000, 1);
        return new List<SplitAudioTrack>
        {
            new(TranscriptSpeaker.Local, leftResampler.ProcessInterleaved(leftSamples.ToArray()), leftPeak > threshold),
            new(TranscriptSpeaker.Remote, rightResampler.ProcessInterleaved(rightSamples.ToArray()), rightPeak > threshold)
        };
    }
}
