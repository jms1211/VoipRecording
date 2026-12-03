namespace VoipRecorder.Core.Audio;

/// <summary>
/// Multi-channel downmixer and fractional-phase linear resampler to a unified target sample rate (e.g. 48 kHz or 16 kHz).
/// Reuses internal scratch buffers to avoid allocations during real-time audio callbacks.
/// </summary>
public sealed class LinearPcmResampler
{
    public double TargetSampleRate { get; }

    private double _sourceSampleRate;
    private int _channelCount;
    private double _phase;
    private float _lastMonoSample;
    private bool _hasLastSample;

    private float[] _monoScratch;
    private float[] _outputScratch;

    public LinearPcmResampler(
        double sourceSampleRate = 48_000,
        double targetSampleRate = 48_000,
        int channelCount = 2,
        int initialMaxFrames = 16_384)
    {
        TargetSampleRate = Math.Max(1.0, targetSampleRate);
        _sourceSampleRate = Math.Max(1.0, sourceSampleRate);
        _channelCount = Math.Max(1, channelCount);

        var cap = Math.Max(256, initialMaxFrames);
        _monoScratch = new float[cap];
        var outCap = (int)Math.Ceiling(cap * (TargetSampleRate / 8_000.0)) + 64;
        _outputScratch = new float[outCap];
    }

    public void ConfigureIfNeeded(double sampleRate, int channelCount)
    {
        var rate = Math.Max(1.0, sampleRate);
        var ch = Math.Max(1, channelCount);
        if (Math.Abs(_sourceSampleRate - rate) > 0.01 || _channelCount != ch)
        {
            _sourceSampleRate = rate;
            _channelCount = ch;
            _phase = 0.0;
            _lastMonoSample = 0.0f;
            _hasLastSample = false;
        }
    }

    public void ProcessInterleavedToRingBuffer(ReadOnlySpan<float> interleavedSamples, LockFreeRingBuffer ringBuffer)
    {
        var written = ProcessInterleavedIntoScratch(interleavedSamples);
        if (written > 0)
        {
            ringBuffer.Write(_outputScratch.AsSpan(0, written));
        }
    }

    public float[] ProcessInterleaved(ReadOnlySpan<float> interleavedSamples)
    {
        var count = ProcessInterleavedIntoScratch(interleavedSamples);
        return count == 0 ? Array.Empty<float>() : _outputScratch[..count];
    }

    private int ProcessInterleavedIntoScratch(ReadOnlySpan<float> interleavedSamples)
    {
        var frameCount = interleavedSamples.Length / _channelCount;
        if (frameCount <= 0)
        {
            return 0;
        }

        if (frameCount > _monoScratch.Length)
        {
            _monoScratch = new float[frameCount];
        }

        if (_channelCount == 1)
        {
            interleavedSamples[..frameCount].CopyTo(_monoScratch.AsSpan(0, frameCount));
        }
        else
        {
            var scale = 1.0f / _channelCount;
            for (var i = 0; i < frameCount; i++)
            {
                var sum = 0.0f;
                var baseIdx = i * _channelCount;
                for (var c = 0; c < _channelCount; c++)
                {
                    sum += interleavedSamples[baseIdx + c];
                }
                _monoScratch[i] = sum * scale;
            }
        }

        if (Math.Abs(_sourceSampleRate - TargetSampleRate) < 0.01)
        {
            if (frameCount > _outputScratch.Length)
            {
                _outputScratch = new float[frameCount];
            }
            _monoScratch.AsSpan(0, frameCount).CopyTo(_outputScratch.AsSpan(0, frameCount));
            _lastMonoSample = _monoScratch[frameCount - 1];
            _hasLastSample = true;
            return frameCount;
        }

        var ratio = _sourceSampleRate / TargetSampleRate;
        var estimatedOut = (int)Math.Ceiling(frameCount / ratio) + 8;
        if (estimatedOut > _outputScratch.Length)
        {
            _outputScratch = new float[estimatedOut];
        }

        var outIndex = 0;
        var pos = _phase;
        var prevSample = _hasLastSample ? _lastMonoSample : _monoScratch[0];

        while (pos < frameCount - 1)
        {
            float sample;
            if (pos < 0.0)
            {
                var frac = (float)(pos + 1.0);
                sample = prevSample + (_monoScratch[0] - prevSample) * frac;
            }
            else
            {
                var idx = (int)pos;
                var frac = (float)(pos - idx);
                var s0 = _monoScratch[idx];
                var s1 = _monoScratch[idx + 1];
                sample = s0 + (s1 - s0) * frac;
            }

            if (outIndex >= _outputScratch.Length)
            {
                Array.Resize(ref _outputScratch, _outputScratch.Length * 2);
            }
            _outputScratch[outIndex++] = sample;
            pos += ratio;
        }

        _phase = pos - frameCount;
        _lastMonoSample = _monoScratch[frameCount - 1];
        _hasLastSample = true;
        return outIndex;
    }
}
