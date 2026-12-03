using NAudio.MediaFoundation;
using NAudio.Wave;
using VoipRecorder.Core.Audio;
using VoipRecorder.Core.Models;

namespace VoipRecorder.Windows.Audio;

/// <summary>
/// Streams 48 kHz audio into WAV, and optionally encodes to `.m4a` (AAC 128 kbps) via Windows Media Foundation.
/// </summary>
public sealed class WindowsAudioFileWriter : IDisposable
{
    public string FinalFilePath { get; }
    public RecordingFileFormat Format { get; }

    private readonly string _workingWavPath;
    private readonly WavAudioFileWriter _wavWriter;
    private bool _finished;

    public WindowsAudioFileWriter(
        string directory,
        string prefix,
        RecordingChannelMode channelMode,
        RecordingFileFormat format,
        int sampleRate = 48_000)
    {
        Format = format;
        var ext = format == RecordingFileFormat.M4a ? "m4a" : "wav";
        FinalFilePath = WavAudioFileWriter.MakeUniqueFilePath(directory, prefix, ext, DateTimeOffset.Now);

        _workingWavPath = format == RecordingFileFormat.M4a
            ? Path.Combine(Path.GetTempPath(), $"LineVoIPTemp_{Guid.NewGuid():N}.wav")
            : FinalFilePath;

        _wavWriter = new WavAudioFileWriter(_workingWavPath, channelMode, sampleRate);
    }

    public double DurationSeconds => _wavWriter.DurationSeconds;

    public void Write(ReadOnlySpan<float> localSamples, ReadOnlySpan<float> remoteSamples)
    {
        if (!_finished)
        {
            _wavWriter.Write(localSamples, remoteSamples);
        }
    }

    public string Finish()
    {
        if (_finished)
        {
            return FinalFilePath;
        }
        _finished = true;
        _wavWriter.Finish();

        if (Format == RecordingFileFormat.M4a)
        {
            try
            {
                MediaFoundationApi.Startup();
                using var reader = new WaveFileReader(_workingWavPath);
                MediaFoundationEncoder.EncodeToAac(reader, FinalFilePath, 128_000);
            }
            finally
            {
                if (File.Exists(_workingWavPath))
                {
                    try { File.Delete(_workingWavPath); } catch { }
                }
            }
        }

        return FinalFilePath;
    }

    public void Dispose()
    {
        try { Finish(); } catch { }
    }
}
