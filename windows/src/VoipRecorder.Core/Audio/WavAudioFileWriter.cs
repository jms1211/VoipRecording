using System.Buffers.Binary;
using System.Text;
using VoipRecorder.Core.Models;

namespace VoipRecorder.Core.Audio;

/// <summary>
/// Streaming 16-bit PCM WAV file writer (48 kHz, 1 or 2 channels).
/// </summary>
public sealed class WavAudioFileWriter : IDisposable
{
    public string FilePath { get; }
    public int SampleRate { get; }
    public RecordingChannelMode ChannelMode { get; }

    private readonly FileStream _stream;
    private readonly int _channels;
    private long _dataByteCount;
    private long _framesWritten;
    private bool _finalized;

    public WavAudioFileWriter(
        string filePath,
        RecordingChannelMode channelMode,
        int sampleRate = 48_000)
    {
        FilePath = filePath;
        SampleRate = sampleRate;
        ChannelMode = channelMode;
        _channels = channelMode == RecordingChannelMode.DualChannelStereo ? 2 : 1;

        var dir = Path.GetDirectoryName(filePath);
        if (!string.IsNullOrEmpty(dir))
        {
            Directory.CreateDirectory(dir);
        }

        _stream = new FileStream(filePath, FileMode.Create, FileAccess.ReadWrite, FileShare.Read);
        WriteHeaderPlaceholder();
    }

    public double DurationSeconds => (double)_framesWritten / SampleRate;

    public void Write(ReadOnlySpan<float> localSamples, ReadOnlySpan<float> remoteSamples)
    {
        if (_finalized)
        {
            return;
        }

        var frameCount = Math.Max(localSamples.Length, remoteSamples.Length);
        if (frameCount <= 0)
        {
            return;
        }

        var pcmBytes = new byte[frameCount * _channels * 2];
        var span = pcmBytes.AsSpan();

        if (ChannelMode == RecordingChannelMode.DualChannelStereo)
        {
            for (var i = 0; i < frameCount; i++)
            {
                var l = i < localSamples.Length ? localSamples[i] : 0f;
                var r = i < remoteSamples.Length ? remoteSamples[i] : 0f;
                WriteInt16(span.Slice(i * 4, 2), l);
                WriteInt16(span.Slice(i * 4 + 2, 2), r);
            }
        }
        else
        {
            var mixed = AudioMixer.MixMono(localSamples, remoteSamples);
            for (var i = 0; i < frameCount; i++)
            {
                WriteInt16(span.Slice(i * 2, 2), mixed[i]);
            }
        }

        _stream.Write(pcmBytes, 0, pcmBytes.Length);
        _dataByteCount += pcmBytes.Length;
        _framesWritten += frameCount;
    }

    public void Finish()
    {
        if (_finalized)
        {
            return;
        }
        _finalized = true;

        _stream.Seek(4, SeekOrigin.Begin);
        Span<byte> sizeBuf = stackalloc byte[4];
        BinaryPrimitives.WriteUInt32LittleEndian(sizeBuf, (uint)Math.Min(uint.MaxValue, 36 + _dataByteCount));
        _stream.Write(sizeBuf);

        _stream.Seek(40, SeekOrigin.Begin);
        BinaryPrimitives.WriteUInt32LittleEndian(sizeBuf, (uint)Math.Min(uint.MaxValue, _dataByteCount));
        _stream.Write(sizeBuf);

        _stream.Flush();
        _stream.Dispose();
    }

    public void Dispose() => Finish();

    private void WriteHeaderPlaceholder()
    {
        Span<byte> header = stackalloc byte[44];
        Encoding.ASCII.GetBytes("RIFF", header[0..4]);
        BinaryPrimitives.WriteUInt32LittleEndian(header[4..8], 36);
        Encoding.ASCII.GetBytes("WAVE", header[8..12]);
        Encoding.ASCII.GetBytes("fmt ", header[12..16]);
        BinaryPrimitives.WriteUInt32LittleEndian(header[16..20], 16); // PCM fmt chunk size
        BinaryPrimitives.WriteUInt16LittleEndian(header[20..22], 1);  // AudioFormat = PCM
        BinaryPrimitives.WriteUInt16LittleEndian(header[22..24], (ushort)_channels);
        BinaryPrimitives.WriteUInt32LittleEndian(header[24..28], (uint)SampleRate);
        var byteRate = SampleRate * _channels * 2;
        BinaryPrimitives.WriteUInt32LittleEndian(header[28..32], (uint)byteRate);
        BinaryPrimitives.WriteUInt16LittleEndian(header[32..34], (ushort)(_channels * 2));
        BinaryPrimitives.WriteUInt16LittleEndian(header[34..36], 16); // BitsPerSample
        Encoding.ASCII.GetBytes("data", header[36..40]);
        BinaryPrimitives.WriteUInt32LittleEndian(header[40..44], 0);
        _stream.Write(header);
    }

    private static void WriteInt16(Span<byte> dest, float sample)
    {
        var clamped = Math.Clamp(sample, -1.0f, 1.0f);
        var value = (short)Math.Round(clamped * 32767.0f);
        BinaryPrimitives.WriteInt16LittleEndian(dest, value);
    }

    public static string MakeUniqueFilePath(string directory, string prefix, string extension, DateTimeOffset createdAt)
    {
        Directory.CreateDirectory(directory);
        var timestamp = createdAt.LocalDateTime.ToString("yyyy-MM-dd_HH-mm-ss");
        var baseName = $"{prefix}_{timestamp}";
        var candidate = Path.Combine(directory, $"{baseName}.{extension}");
        if (!File.Exists(candidate))
        {
            return candidate;
        }

        var index = 1;
        while (true)
        {
            var next = Path.Combine(directory, $"{baseName}_{index}.{extension}");
            if (!File.Exists(next))
            {
                return next;
            }
            index++;
        }
    }
}
