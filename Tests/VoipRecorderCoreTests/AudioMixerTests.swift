import Testing
@testable import VoipRecorderCore

@Suite("AudioMixerTests")
struct AudioMixerTests {
    @Test func packInterleavedStereoIsolatesChannels() {
        let local: [Float] = [0.25, 0.5, -0.75]
        let remote: [Float] = [-0.1, 0.9]
        let packed = AudioMixer.packInterleavedStereo(local: local, remote: remote)
        #expect(packed == [0.25, -0.1, 0.5, 0.9, -0.75, 0.0])
    }

    @Test func mixMonoSoftLimitsHighAmplitude() {
        let local: [Float] = [1.0, 1.0, 0.1]
        let remote: [Float] = [1.0, 1.0, 0.1]
        let mixed = AudioMixer.mixMono(local: local, remote: remote)
        #expect(mixed.count == 3)
        #expect(mixed[0] <= 1.0)
        #expect(mixed[0] > 0.85)
        #expect(abs(mixed[2] - (0.2 * 0.70710677)) < 1e-5)
    }

    @Test func computeNormalizedLevel() {
        #expect(AudioMixer.computeNormalizedLevel(samples: []) == 0)
        #expect(AudioMixer.computeNormalizedLevel(samples: [0, 0, 0, 0]) == 0)
        let fullScale = AudioMixer.computeNormalizedLevel(samples: [1.0, -1.0, 1.0, -1.0])
        #expect(abs(fullScale - 1.0) < 1e-3)

        // -20 dB amplitude (0.1) -> (-20 - -60)/60 = 0.6667
        let minus20dB = AudioMixer.computeNormalizedLevel(samples: [0.1, -0.1, 0.1, -0.1])
        #expect(abs(minus20dB - (2.0 / 3.0)) < 1e-2)
    }
}
