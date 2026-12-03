using System.Buffers.Binary;
using System.Text;
using VoipRecorder.Core.Transcript;

namespace VoipRecorder.Core.Audio;

public sealed record SplitAudioTrack(
    TranscriptSpeaker Speaker,
    float[] Samples16kHz,
    bool HasSignal
);

/// <summary>
/// Parses 16-bit PCM or 32-bit float WAV files, splits stereo into Local (L) and Remote (R)
/// tracks, detects silent tracks, and resamples each active track to 16 kHz mono for Whisper.
/// </summary>
public static class AudioChannelSplitter
{
    private const float SignalThreshold = 0.001f;

    public static List<SplitAudioTrack> SplitWavTo16kHzMono(string wavFilePath)
    {
        using var stream = File.OpenRead(wavFilePath);
        using var reader = new BinaryReader(stream, Encoding.ASCII, leaveOpen: true);

        var riff = reader.ReadBytes(4);
        if (riff.Length < 4 || Encoding.ASCII.GetString(riff) != "RIFF")
        {
            throw new InvalidDataException("Not a valid RIFF WAV file.");
        }
        _ = reader.ReadUInt32(); // file size
        if (Encoding.ASCII.GetString(reader.ReadBytes(4)) != "WAVE")
        {
            throw new InvalidDataException("Not a WAVE file.");
        }

        ushort audioFormat = 0;
        ushort channels = 0;
        int sampleRate = 0;
        ushort bitsPerSample = 0;
        byte[]? dataBytes = null;

        while (stream.Position + 8 <= stream.Length)
        {
            var chunkId = Encoding.ASCII.GetString(reader.ReadBytes(4));
            var chunkSize = reader.ReadUInt32();
            if (chunkId == "fmt ")
            {
                var fmtStart = stream.Position;
                audioFormat = reader.ReadUInt16();
                channels = reader.ReadUInt16();
                sampleRate = (int)reader.ReadUInt32();
                _ = reader.ReadUInt32(); // byteRate
                _ = reader.ReadUInt16(); // blockAlign
                bitsPerSample = reader.ReadUInt16();
                var consumed = stream.Position - fmtStart;
                if (chunkSize > consumed)
                {
                    stream.Seek(chunkSize - consumed, SeekOrigin.Current);
                }
            }
            else if (chunkId == "data")
            {
                dataBytes = reader.ReadBytes((int)chunkSize);
                break;
            }
            else
            {
                stream.Seek(chunkSize, SeekOrigin.Current);
            }

            if ((chunkSize & 1) == 1 && stream.Position < stream.Length)
            {
                stream.Seek(1, SeekOrigin.Current);
            }
        }

        if (dataBytes is null || channels == 0 || sampleRate <= 0)
        {
            throw new InvalidDataException("WAV file missing fmt/data chunks.");
        }

        return SplitPcmBytesTo16kHzMono(dataBytes, audioFormat, channels, sampleRate, bitsPerSample);
    }

    public static List<SplitAudioTrack> SplitPcmBytesTo16kHzMono(
        ReadOnlySpan<byte> dataBytes,
        ushort audioFormat,
        int channels,
        int sampleRate,
        ushort bitsPerSample)
    {
        var bytesPerSample = bitsPerSample / 8;
        if (bytesPerSample <= 0 || channels <= 0)
        {
            throw new InvalidDataException("Unsupported WAV sample format.");
        }

        var frameCount = dataBytes.Length / (bytesPerSample * channels);
        if (frameCount <= 0)
        {
            return new List<SplitAudioTrack>();
        }

        if (channels == 1)
        {
            var mono = new float[frameCount];
            var peak = 0f;
            for (var i = 0; i < frameCount; i++)
            {
                var s = ReadNormalizedSample(dataBytes, i * bytesPerSample, audioFormat, bitsPerSample);
                mono[i] = s;
                var abs = MathF.Abs(s);
                if (abs > peak) peak = abs;
            }

            var resampler = new LinearPcmResampler(sampleRate, 16_000, 1);
            var samples16k = resampler.ProcessInterleaved(mono);
            return new List<SplitAudioTrack>
            {
                new(TranscriptSpeaker.Mixed, samples16k, peak > SignalThreshold)
            };
        }

        var left = new float[frameCount];
        var right = new float[frameCount];
        var leftPeak = 0f;
        var rightPeak = 0f;
        var frameStride = bytesPerSample * channels;

        for (var i = 0; i < frameCount; i++)
        {
            var baseOffset = i * frameStride;
            var l = ReadNormalizedSample(dataBytes, baseOffset, audioFormat, bitsPerSample);
            var r = ReadNormalizedSample(dataBytes, baseOffset + bytesPerSample, audioFormat, bitsPerSample);
            left[i] = l;
            right[i] = r;

            var absL = MathF.Abs(l);
            var absR = MathF.Abs(r);
            if (absL > leftPeak) leftPeak = absL;
            if (absR > rightPeak) rightPeak = absR;
        }

        var leftResampler = new LinearPcmResampler(sampleRate, 16_000, 1);
        var rightResampler = new LinearPcmResampler(sampleRate, 16_000, 1);

        return new List<SplitAudioTrack>
        {
            new(TranscriptSpeaker.Local, leftResampler.ProcessInterleaved(left), leftPeak > SignalThreshold),
            new(TranscriptSpeaker.Remote, rightResampler.ProcessInterleaved(right), rightPeak > SignalThreshold)
        };
    }

    public static double ReadWavDurationSeconds(string wavFilePath)
    {
        try
        {
            using var stream = File.OpenRead(wavFilePath);
            using var reader = new BinaryReader(stream, Encoding.ASCII, leaveOpen: true);
            if (Encoding.ASCII.GetString(reader.ReadBytes(4)) != "RIFF") return 0;
            _ = reader.ReadUInt32();
            if (Encoding.ASCII.GetString(reader.ReadBytes(4)) != "WAVE") return 0;

            int byteRate = 0;
            uint dataSize = 0;
            while (stream.Position + 8 <= stream.Length)
            {
                var id = Encoding.ASCII.GetString(reader.ReadBytes(4));
                var size = reader.ReadUInt32();
                if (id == "fmt ")
                {
                    var start = stream.Position;
                    _ = reader.ReadUInt16();
                    _ = reader.ReadUInt16();
                    _ = reader.ReadUInt32();
                    byteRate = (int)reader.ReadUInt32();
                    var consumed = stream.Position - start;
                    if (size > consumed) stream.Seek(size - consumed, SeekOrigin.Current);
                }
                else if (id == "data")
                {
                    dataSize = size;
                    break;
                }
                else
                {
                    stream.Seek(size, SeekOrigin.Current);
                }
            }
            return byteRate > 0 ? (double)dataSize / byteRate : 0;
        }
        catch
        {
            return 0;
        }
    }

    private static float ReadNormalizedSample(ReadOnlySpan<byte> data, int offset, ushort audioFormat, ushort bitsPerSample)
    {
        // audioFormat == 3 is IEEE float; 1 is PCM
        if (audioFormat == 3 && bitsPerSample == 32)
        {
            return BinaryPrimitives.ReadSingleLittleEndian(data.Slice(offset, 4));
        }

        if (bitsPerSample == 16)
        {
            var pcm16 = BinaryPrimitives.ReadInt16LittleEndian(data.Slice(offset, 2));
            return pcm16 / 32768.0f;
        }

        if (bitsPerSample == 32)
        {
            var pcm32 = BinaryPrimitives.ReadInt32LittleEndian(data.Slice(offset, 4));
            return pcm32 / 2147483648.0f;
        }

        throw new InvalidDataException($"Unsupported WAV format: format={audioFormat}, bits={bitsPerSample}");
    }
}
