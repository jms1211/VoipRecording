using VoipRecorder.Core.Audio;
using VoipRecorder.Core.Detection;
using VoipRecorder.Core.Models;
using VoipRecorder.Core.Transcript;
using Xunit;

namespace VoipRecorder.Core.Tests;

public sealed class LockFreeRingBufferTests
{
    [Fact]
    public void WriteReadWrapAroundAndDropOldest()
    {
        var rb = new LockFreeRingBuffer(8);
        Assert.Equal(0, rb.AvailableToRead);
        Assert.Equal(8, rb.AvailableToWrite);

        Assert.Equal(5, rb.Write(new float[] { 1, 2, 3, 4, 5 }));
        Assert.Equal(new float[] { 1, 2, 3 }, rb.Read(3));
        Assert.Equal(2, rb.AvailableToRead);

        Assert.Equal(6, rb.Write(new float[] { 6, 7, 8, 9, 10, 11 }));
        Assert.Equal(8, rb.AvailableToRead);
        Assert.Equal(0, rb.Write(new float[] { 99 }));

        Assert.Equal(3, rb.DropOldest(3));
        Assert.Equal(new float[] { 7, 8, 9, 10, 11 }, rb.Read(10));
        Assert.Equal(0, rb.AvailableToRead);
    }

    [Fact]
    public async Task ConcurrentSingleProducerSingleConsumer()
    {
        var rb = new LockFreeRingBuffer(4096);
        const int total = 50_000;

        var producer = Task.Run(() =>
        {
            var next = 0;
            var chunk = new float[128];
            while (next < total)
            {
                var count = Math.Min(chunk.Length, total - next);
                for (var i = 0; i < count; i++) chunk[i] = next + i;
                var written = rb.Write(chunk.AsSpan(0, count));
                next += written;
                if (written == 0) Thread.Yield();
            }
        });

        var consumer = Task.Run(() =>
        {
            var received = new List<float>(total);
            var buf = new float[256];
            while (received.Count < total)
            {
                var n = rb.Read(buf);
                if (n == 0) Thread.Yield();
                else received.AddRange(buf.AsSpan(0, n).ToArray());
            }
            return received;
        });

        await Task.WhenAll(producer, consumer);
        var result = await consumer;
        Assert.Equal(total, result.Count);
        for (var i = 0; i < total; i++)
        {
            Assert.Equal((float)i, result[i]);
        }
    }
}

public sealed class ResamplerAndMixerTests
{
    [Fact]
    public void Upsample16kMonoTo48k()
    {
        var resampler = new LinearPcmResampler(16_000, 48_000, 1);
        var input = Enumerable.Range(0, 160)
            .Select(i => MathF.Sin(2f * MathF.PI * 440f * i / 16_000f))
            .ToArray();

        var output = resampler.ProcessInterleaved(input);
        Assert.InRange(output.Length, 460, 490);
        Assert.True(output.Max(MathF.Abs) > 0.9f);
    }

    [Fact]
    public void MixMonoSoftLimitsAndStereoPacksChannels()
    {
        var packed = AudioMixer.PackInterleavedStereo(new[] { 0.25f, -0.5f }, new[] { 0.9f });
        Assert.Equal(new[] { 0.25f, 0.9f, -0.5f, 0f }, packed);

        var mixed = AudioMixer.MixMono(new[] { 1.0f }, new[] { 1.0f });
        Assert.InRange(mixed[0], 0.85f, 1.0f);

        Assert.Equal(0f, AudioMixer.ComputeNormalizedLevel(Array.Empty<float>()));
        Assert.Equal(1.0f, AudioMixer.ComputeNormalizedLevel(new[] { 1f, -1f }), 3);
    }
}

public sealed class WavAndSplitterTests
{
    [Fact]
    public void WriteWavSplitChannelsAndDetectSilence()
    {
        var tempDir = Path.Combine(Path.GetTempPath(), $"VoipWinTests_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tempDir);
        try
        {
            var wavPath = Path.Combine(tempDir, "test.wav");
            const int frames = 4800;
            var local = Enumerable.Range(0, frames)
                .Select(i => 0.5f * MathF.Sin(2f * MathF.PI * 440f * i / 48_000f))
                .ToArray();
            var remote = new float[frames];

            using (var writer = new WavAudioFileWriter(wavPath, RecordingChannelMode.DualChannelStereo, 48_000))
            {
                writer.Write(local, remote);
                writer.Finish();
            }

            Assert.True(File.Exists(wavPath));
            Assert.Equal(0.1, AudioChannelSplitter.ReadWavDurationSeconds(wavPath), 2);

            var split = AudioChannelSplitter.SplitWavTo16kHzMono(wavPath);
            Assert.Equal(2, split.Count);
            Assert.True(split[0].HasSignal);
            Assert.Equal(TranscriptSpeaker.Local, split[0].Speaker);
            Assert.False(split[1].HasSignal);
            Assert.Equal(TranscriptSpeaker.Remote, split[1].Speaker);
            Assert.InRange(split[0].Samples16kHz.Length, 1550, 1650); // 0.1s at 16kHz
        }
        finally
        {
            Directory.Delete(tempDir, recursive: true);
        }
    }
}

public sealed class CallDetectorAndTranscriptTests
{
    [Fact]
    public void LineExecutableMatching()
    {
        Assert.True(AudioProcessInfo.IsLineExecutable("LINE.exe"));
        Assert.True(AudioProcessInfo.IsLineExecutable("LineCall"));
        Assert.True(AudioProcessInfo.IsLineExecutable("LINE.AudioService.exe"));
        Assert.False(AudioProcessInfo.IsLineExecutable("chrome.exe"));
    }

    [Fact]
    public void CallDetectorDebouncesStartAndStop()
    {
        var sm = new LineCallStateMachine(TimeSpan.FromSeconds(1.5), TimeSpan.FromSeconds(3.0));
        var t0 = DateTimeOffset.FromUnixTimeSeconds(1000);
        var active = new[] { new AudioProcessInfo(100, "LINE", "LINE.exe", true, true, true) };
        var inactive = new[] { new AudioProcessInfo(100, "LINE", "LINE.exe", false, false, false) };

        Assert.Equal(LineCallStateKind.NotRunning, sm.Evaluate(Array.Empty<AudioProcessInfo>(), false, t0).Status.Kind);
        Assert.Null(sm.Evaluate(active, true, t0.AddSeconds(1)).CallTransition);
        Assert.Equal(true, sm.Evaluate(active, true, t0.AddSeconds(2.6)).CallTransition);
        Assert.Null(sm.Evaluate(inactive, true, t0.AddSeconds(4)).CallTransition);
        Assert.Equal(false, sm.Evaluate(inactive, true, t0.AddSeconds(7.1)).CallTransition);
    }

    [Fact]
    public void MergeFormatAndPersistTranscript()
    {
        var merged = CallTranscript.Merge(new[]
        {
            new TranscriptSegment(TranscriptSpeaker.Remote, 4.5, 7.0, " 明天下午三點嗎？ "),
            new TranscriptSegment(TranscriptSpeaker.Local, 1.5, 4.25, "哈囉，約個時間"),
            new TranscriptSegment(TranscriptSpeaker.Local, 2.0, 2.5, "   ")
        });

        Assert.Equal(2, merged.Count);
        Assert.Equal(TranscriptSpeaker.Local, merged[0].Speaker);

        var transcript = new CallTranscript("LINE_test.m4a", "zh", DateTimeOffset.FromUnixTimeSeconds(1_700_000_000), merged);
        Assert.Contains("[00:00:01] **我**：哈囉，約個時間", transcript.ToMarkdown());
        Assert.Contains("00:00:01,500 --> 00:00:04,250", transcript.ToSrt());

        var tempDir = Path.Combine(Path.GetTempPath(), $"VoipTranscriptTests_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tempDir);
        try
        {
            var audioPath = Path.Combine(tempDir, "LINE_test.m4a");
            TranscriptStorage.Save(transcript, audioPath);
            var loaded = TranscriptStorage.Load(audioPath);
            Assert.NotNull(loaded);
            Assert.Equal(transcript.AudioFilename, loaded!.AudioFilename);
            Assert.Equal(2, loaded.Segments.Count);

            var srtPath = TranscriptStorage.ExportSrt(transcript, audioPath);
            Assert.True(File.Exists(srtPath));

            TranscriptStorage.DeleteSidecars(audioPath);
            Assert.Null(TranscriptStorage.Load(audioPath));
        }
        finally
        {
            Directory.Delete(tempDir, recursive: true);
        }
    }
}
