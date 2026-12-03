import Foundation
import Testing
@testable import VoipRecorderCore

@Suite("AudioResamplerTests")
struct AudioResamplerTests {
    @Test func upsample16kMonoTo48k() {
        let resampler = LinearPCMDownmixerResampler(
            sourceSampleRate: 16_000,
            targetSampleRate: 48_000,
            channelCount: 1,
            isInterleaved: true
        )

        // 160 samples at 16 kHz = 10 ms -> ~480 samples at 48 kHz
        let input = (0..<160).map { sin(2.0 * Float.pi * 440.0 * Float($0) / 16_000.0) }
        let output = resampler.process(samples: input, channels: 1, isInterleaved: true)

        #expect(output.count > 460)
        #expect(output.count < 490)
        let maxAbs = output.map(abs).max() ?? 0
        #expect(maxAbs > 0.9)
    }

    @Test func downmixInterleavedAndNonInterleavedStereo48k() {
        let interleavedResampler = LinearPCMDownmixerResampler(
            sourceSampleRate: 48_000,
            targetSampleRate: 48_000,
            channelCount: 2,
            isInterleaved: true
        )
        // L = 0.8, R = -0.2 -> avg = 0.3
        let interleavedInput: [Float] = [0.8, -0.2, 0.8, -0.2, 0.8, -0.2]
        let interleavedOut = interleavedResampler.process(samples: interleavedInput, channels: 2, isInterleaved: true)
        #expect(interleavedOut.count == 3)
        for sample in interleavedOut {
            #expect(abs(sample - 0.3) < 1e-5)
        }

        let planarResampler = LinearPCMDownmixerResampler(
            sourceSampleRate: 48_000,
            targetSampleRate: 48_000,
            channelCount: 2,
            isInterleaved: false
        )
        let planarInput: [Float] = [0.8, 0.8, 0.8, -0.2, -0.2, -0.2]
        let planarOut = planarResampler.process(samples: planarInput, channels: 2, isInterleaved: false)
        #expect(planarOut.count == 3)
        for sample in planarOut {
            #expect(abs(sample - 0.3) < 1e-5)
        }
    }

    @Test func resample44100StereoTo48000Mono() {
        let resampler = LinearPCMDownmixerResampler(
            sourceSampleRate: 44_100,
            targetSampleRate: 48_000,
            channelCount: 2,
            isInterleaved: true
        )
        let chunk = [Float](repeating: 0.5, count: 441 * 2) // 10 ms stereo at 44.1 kHz
        let out = resampler.process(samples: chunk, channels: 2, isInterleaved: true)
        #expect(out.count > 465)
        #expect(out.count < 490)
        for s in out {
            #expect(abs(s - 0.5) < 1e-4)
        }
    }
}
