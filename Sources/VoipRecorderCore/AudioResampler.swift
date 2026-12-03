import AVFoundation
import CoreAudio
import Foundation

/// Real-time-safe PCM downmixer (multi-channel -> mono) and linear resampler (any rate -> 48 kHz).
/// Pre-allocates scratch storage so `process(...)` performs zero heap allocations on audio threads.
public final class LinearPCMDownmixerResampler: @unchecked Sendable {
    public let targetSampleRate: Double
    private var sourceSampleRate: Double
    private var channelCount: Int
    private var isInterleaved: Bool

    private var phase: Double = 0.0
    private var lastMonoSample: Float = 0.0
    private var hasLastSample: Bool = false

    private var monoScratch: [Float]
    private var outputScratch: [Float]

    public init(
        sourceSampleRate: Double = 48_000,
        targetSampleRate: Double = 48_000,
        channelCount: Int = 2,
        isInterleaved: Bool = true,
        maxInputFrames: Int = 16_384
    ) {
        self.sourceSampleRate = max(1, sourceSampleRate)
        self.targetSampleRate = max(1, targetSampleRate)
        self.channelCount = max(1, channelCount)
        self.isInterleaved = isInterleaved
        let cap = max(256, maxInputFrames)
        self.monoScratch = [Float](repeating: 0, count: cap)
        let maxOut = Int(ceil(Double(cap) * (self.targetSampleRate / 8_000.0))) + 64
        self.outputScratch = [Float](repeating: 0, count: maxOut)
    }

    public func configureIfNeeded(sampleRate: Double, channelCount: Int, isInterleaved: Bool) {
        let clampedRate = max(1, sampleRate)
        let clampedChannels = max(1, channelCount)
        if abs(self.sourceSampleRate - clampedRate) > 0.01
            || self.channelCount != clampedChannels
            || self.isInterleaved != isInterleaved {
            self.sourceSampleRate = clampedRate
            self.channelCount = clampedChannels
            self.isInterleaved = isInterleaved
            self.phase = 0.0
            self.lastMonoSample = 0.0
            self.hasLastSample = false
        }
    }

    /// Processes a Core Audio `AudioBufferList` (Float32 PCM) and writes resampled mono samples into `ringBuffer`.
    /// Safe to call from a real-time IOProc thread as long as frameCount <= scratch capacity.
    public func process(audioBufferList: UnsafePointer<AudioBufferList>, into ringBuffer: AudioRingBuffer) {
        let ablPointer = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: audioBufferList))
        guard let firstBuffer = ablPointer.first, firstBuffer.mData != nil else { return }

        let bytesPerSample = MemoryLayout<Float>.size
        let frameCount: Int
        if isInterleaved || ablPointer.count == 1 {
            let channels = max(1, Int(firstBuffer.mNumberChannels))
            frameCount = Int(firstBuffer.mDataByteSize) / (bytesPerSample * channels)
        } else {
            frameCount = Int(firstBuffer.mDataByteSize) / bytesPerSample
        }

        guard frameCount > 0 else { return }
        if frameCount > monoScratch.count {
            monoScratch = [Float](repeating: 0, count: frameCount)
        }

        // Downmix to mono into monoScratch[0..<frameCount]
        if isInterleaved || ablPointer.count == 1 {
            let channels = max(1, Int(firstBuffer.mNumberChannels))
            let ptr = firstBuffer.mData!.assumingMemoryBound(to: Float.self)
            if channels == 1 {
                for i in 0..<frameCount {
                    monoScratch[i] = ptr[i]
                }
            } else {
                let scale = 1.0 / Float(channels)
                for i in 0..<frameCount {
                    var sum: Float = 0
                    let base = i * channels
                    for ch in 0..<channels {
                        sum += ptr[base + ch]
                    }
                    monoScratch[i] = sum * scale
                }
            }
        } else {
            let bufferCount = ablPointer.count
            let scale = 1.0 / Float(bufferCount)
            for i in 0..<frameCount {
                monoScratch[i] = 0
            }
            for buf in ablPointer {
                guard let mData = buf.mData else { continue }
                let ptr = mData.assumingMemoryBound(to: Float.self)
                let bufFrames = min(frameCount, Int(buf.mDataByteSize) / bytesPerSample)
                for i in 0..<bufFrames {
                    monoScratch[i] += ptr[i] * scale
                }
            }
        }

        resampleMonoScratch(frameCount: frameCount, into: ringBuffer)
    }

    /// Processes an `AVAudioPCMBuffer` (Float32) and pushes 48 kHz mono samples into `ringBuffer`.
    public func process(pcmBuffer: AVAudioPCMBuffer, into ringBuffer: AudioRingBuffer) {
        let format = pcmBuffer.format
        let frameCount = Int(pcmBuffer.frameLength)
        guard frameCount > 0, let channelData = pcmBuffer.floatChannelData else { return }

        configureIfNeeded(
            sampleRate: format.sampleRate,
            channelCount: Int(format.channelCount),
            isInterleaved: format.isInterleaved
        )

        if frameCount > monoScratch.count {
            monoScratch = [Float](repeating: 0, count: frameCount)
        }

        let channels = Int(format.channelCount)
        if format.isInterleaved && channels > 1 {
            let ptr = channelData[0]
            let scale = 1.0 / Float(channels)
            for i in 0..<frameCount {
                var sum: Float = 0
                let base = i * channels
                for ch in 0..<channels {
                    sum += ptr[base + ch]
                }
                monoScratch[i] = sum * scale
            }
        } else if channels == 1 {
            let ptr = channelData[0]
            for i in 0..<frameCount {
                monoScratch[i] = ptr[i]
            }
        } else {
            let scale = 1.0 / Float(channels)
            for i in 0..<frameCount {
                var sum: Float = 0
                for ch in 0..<channels {
                    sum += channelData[ch][i]
                }
                monoScratch[i] = sum * scale
            }
        }

        resampleMonoScratch(frameCount: frameCount, into: ringBuffer)
    }

    /// Convenience deterministic method for unit tests and offline processing.
    public func process(samples: [Float], channels: Int = 1, isInterleaved: Bool = true) -> [Float] {
        guard !samples.isEmpty else { return [] }
        let ch = max(1, channels)
        let frameCount = samples.count / ch
        guard frameCount > 0 else { return [] }

        if frameCount > monoScratch.count {
            monoScratch = [Float](repeating: 0, count: frameCount)
        }

        if ch == 1 {
            for i in 0..<frameCount {
                monoScratch[i] = samples[i]
            }
        } else if isInterleaved {
            let scale = 1.0 / Float(ch)
            for i in 0..<frameCount {
                var sum: Float = 0
                let base = i * ch
                for c in 0..<ch {
                    sum += samples[base + c]
                }
                monoScratch[i] = sum * scale
            }
        } else {
            let scale = 1.0 / Float(ch)
            for i in 0..<frameCount {
                var sum: Float = 0
                for c in 0..<ch {
                    sum += samples[c * frameCount + i]
                }
                monoScratch[i] = sum * scale
            }
        }

        let outCount = resampleMonoScratchToOutput(frameCount: frameCount)
        return Array(outputScratch[0..<outCount])
    }

    private func resampleMonoScratch(frameCount: Int, into ringBuffer: AudioRingBuffer) {
        if abs(sourceSampleRate - targetSampleRate) < 0.01 {
            monoScratch.withUnsafeBufferPointer { buf in
                let slice = UnsafeBufferPointer(start: buf.baseAddress, count: frameCount)
                _ = ringBuffer.write(slice)
            }
            lastMonoSample = monoScratch[frameCount - 1]
            hasLastSample = true
            return
        }

        let outCount = resampleMonoScratchToOutput(frameCount: frameCount)
        if outCount > 0 {
            outputScratch.withUnsafeBufferPointer { buf in
                let slice = UnsafeBufferPointer(start: buf.baseAddress, count: outCount)
                _ = ringBuffer.write(slice)
            }
        }
    }

    private func resampleMonoScratchToOutput(frameCount: Int) -> Int {
        guard frameCount > 0 else { return 0 }

        if abs(sourceSampleRate - targetSampleRate) < 0.01 {
            if frameCount > outputScratch.count {
                outputScratch = [Float](repeating: 0, count: frameCount)
            }
            for i in 0..<frameCount {
                outputScratch[i] = monoScratch[i]
            }
            lastMonoSample = monoScratch[frameCount - 1]
            hasLastSample = true
            return frameCount
        }

        let ratio = sourceSampleRate / targetSampleRate
        let estimatedOut = Int(ceil(Double(frameCount) / ratio)) + 8
        if estimatedOut > outputScratch.count {
            outputScratch = [Float](repeating: 0, count: estimatedOut)
        }

        var outIndex = 0
        var pos = phase
        let prevSample = hasLastSample ? lastMonoSample : monoScratch[0]

        while pos < Double(frameCount - 1) {
            let sample: Float
            if pos < 0.0 {
                let frac = Float(pos + 1.0)
                sample = prevSample + (monoScratch[0] - prevSample) * frac
            } else {
                let idx = Int(pos)
                let frac = Float(pos - Double(idx))
                let s0 = monoScratch[idx]
                let s1 = monoScratch[idx + 1]
                sample = s0 + (s1 - s0) * frac
            }

            if outIndex >= outputScratch.count {
                outputScratch.append(sample)
            } else {
                outputScratch[outIndex] = sample
            }
            outIndex += 1
            pos += ratio
        }

        // Carry fractional remainder relative to the end of this block into next block.
        phase = pos - Double(frameCount)
        lastMonoSample = monoScratch[frameCount - 1]
        hasLastSample = true
        return outIndex
    }
}
