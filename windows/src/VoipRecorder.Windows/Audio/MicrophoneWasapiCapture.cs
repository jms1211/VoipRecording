using NAudio.CoreAudioApi;
using NAudio.Wave;
using VoipRecorder.Core.Audio;

namespace VoipRecorder.Windows.Audio;

/// <summary>
/// Captures default microphone input via WASAPI and resamples to 48 kHz mono float32.
/// </summary>
public sealed class MicrophoneWasapiCapture : IDisposable
{
    public const int TargetSampleRate = 48_000;

    private WasapiCapture? _capture;
    private LinearPcmResampler? _resampler;
    private float[] _conversionScratch = Array.Empty<float>();

    public void Start(LockFreeRingBuffer ringBuffer)
    {
        Stop();

        var capture = new WasapiCapture();
        var waveFormat = capture.WaveFormat;
        var resampler = new LinearPcmResampler(
            sourceSampleRate: waveFormat.SampleRate,
            targetSampleRate: TargetSampleRate,
            channelCount: waveFormat.Channels);

        _resampler = resampler;
        capture.DataAvailable += (_, args) =>
        {
            if (args.BytesRecorded <= 0)
            {
                return;
            }

            if (waveFormat.Encoding == WaveFormatEncoding.IeeeFloat)
            {
                var sampleCount = args.BytesRecorded / 4;
                EnsureScratch(sampleCount);
                Buffer.BlockCopy(args.Buffer, 0, _conversionScratch, 0, sampleCount * 4);
                resampler.ProcessInterleavedToRingBuffer(_conversionScratch.AsSpan(0, sampleCount), ringBuffer);
            }
            else if (waveFormat.BitsPerSample == 16)
            {
                var sampleCount = args.BytesRecorded / 2;
                EnsureScratch(sampleCount);
                for (var i = 0; i < sampleCount; i++)
                {
                    var sample = BitConverter.ToInt16(args.Buffer, i * 2);
                    _conversionScratch[i] = sample / 32768.0f;
                }
                resampler.ProcessInterleavedToRingBuffer(_conversionScratch.AsSpan(0, sampleCount), ringBuffer);
            }
        };

        capture.StartRecording();
        _capture = capture;
    }

    public void Stop()
    {
        if (_capture is null)
        {
            return;
        }

        try
        {
            _capture.StopRecording();
        }
        catch
        {
        }
        _capture.Dispose();
        _capture = null;
        _resampler = null;
    }

    public void Dispose() => Stop();

    private void EnsureScratch(int count)
    {
        if (_conversionScratch.Length < count)
        {
            _conversionScratch = new float[count];
        }
    }
}
