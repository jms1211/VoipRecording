import Foundation

/// Pure, deterministic audio mixing and metering helpers.
public enum AudioMixer {
    /// Packs local (left) and remote (right) mono buffers into an interleaved stereo buffer `[L0, R0, L1, R1, ...]`.
    public static func packInterleavedStereo(local: [Float], remote: [Float]) -> [Float] {
        let count = max(local.count, remote.count)
        guard count > 0 else { return [] }
        var interleaved = [Float](repeating: 0, count: count * 2)
        for i in 0..<count {
            interleaved[i * 2] = i < local.count ? local[i] : 0
            interleaved[i * 2 + 1] = i < remote.count ? remote[i] : 0
        }
        return interleaved
    }

    /// Mixes local and remote mono tracks into a single mono track with soft-clipping (`tanh`)
    /// so simultaneous speech never clips harshly.
    public static func mixMono(local: [Float], remote: [Float]) -> [Float] {
        let count = max(local.count, remote.count)
        guard count > 0 else { return [] }
        var mixed = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let l = i < local.count ? local[i] : 0
            let r = i < remote.count ? remote[i] : 0
            let sum = (l + r) * 0.70710677 // -3 dB headroom before soft limiter
            mixed[i] = abs(sum) > 0.9 ? tanh(sum) : sum
        }
        return mixed
    }

    /// Computes a normalized UI meter level in `0.0 ... 1.0` mapped from `-60 dBFS ... 0 dBFS`.
    public static func computeNormalizedLevel(samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sumSquares: Float = 0
        for s in samples {
            sumSquares += s * s
        }
        let rms = sqrt(sumSquares / Float(samples.count))
        guard rms > 1e-6 else { return 0 }
        let db = 20.0 * log10(rms)
        let minDB: Float = -60.0
        let normalized = (db - minDB) / (0.0 - minDB)
        return min(1.0, max(0.0, normalized))
    }
}
