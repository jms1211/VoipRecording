namespace VoipRecorder.Core.Audio;

public static class AudioMixer
{
    public static float[] PackInterleavedStereo(ReadOnlySpan<float> local, ReadOnlySpan<float> remote)
    {
        var count = Math.Max(local.Length, remote.Length);
        if (count == 0)
        {
            return Array.Empty<float>();
        }

        var interleaved = new float[count * 2];
        for (var i = 0; i < count; i++)
        {
            interleaved[i * 2] = i < local.Length ? local[i] : 0f;
            interleaved[i * 2 + 1] = i < remote.Length ? remote[i] : 0f;
        }
        return interleaved;
    }

    public static float[] MixMono(ReadOnlySpan<float> local, ReadOnlySpan<float> remote)
    {
        var count = Math.Max(local.Length, remote.Length);
        if (count == 0)
        {
            return Array.Empty<float>();
        }

        var mixed = new float[count];
        for (var i = 0; i < count; i++)
        {
            var l = i < local.Length ? local[i] : 0f;
            var r = i < remote.Length ? remote[i] : 0f;
            var sum = (l + r) * 0.70710677f;
            mixed[i] = MathF.Abs(sum) > 0.9f ? MathF.Tanh(sum) : sum;
        }
        return mixed;
    }

    public static float ComputeNormalizedLevel(ReadOnlySpan<float> samples)
    {
        if (samples.IsEmpty)
        {
            return 0f;
        }

        var sumSquares = 0.0;
        for (var i = 0; i < samples.Length; i++)
        {
            var s = samples[i];
            sumSquares += s * s;
        }

        var rms = MathF.Sqrt((float)(sumSquares / samples.Length));
        if (rms <= 1e-6f)
        {
            return 0f;
        }

        var db = 20.0f * MathF.Log10(rms);
        const float minDb = -60.0f;
        var normalized = (db - minDb) / (0.0f - minDb);
        return Math.Clamp(normalized, 0f, 1f);
    }
}
