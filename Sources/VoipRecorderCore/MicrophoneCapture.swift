@preconcurrency import AVFoundation
import Foundation

/// Captures local microphone input via `AVAudioEngine` and writes 48 kHz mono Float32 samples
/// into a lock-free `AudioRingBuffer`.
public final class MicrophoneCapture: @unchecked Sendable {
    public static let targetSampleRate: Double = 48_000

    private var engine: AVAudioEngine?
    private var isRunning = false

    public init() {}

    deinit {
        stop()
    }

    public static func authorizationStatus() -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    public static func ensureAuthorization() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    public func start(into ringBuffer: AudioRingBuffer) throws {
        stop()

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let hardwareFormat = inputNode.outputFormat(forBus: 0)

        guard hardwareFormat.sampleRate > 0, hardwareFormat.channelCount > 0 else {
            throw RecorderError.microphonePermissionDenied
        }

        let resampler = LinearPCMDownmixerResampler(
            sourceSampleRate: hardwareFormat.sampleRate,
            targetSampleRate: Self.targetSampleRate,
            channelCount: Int(hardwareFormat.channelCount),
            isInterleaved: hardwareFormat.isInterleaved
        )

        inputNode.installTap(onBus: 0, bufferSize: 2048, format: nil) { buffer, _ in
            resampler.process(pcmBuffer: buffer, into: ringBuffer)
        }

        engine.prepare()
        try engine.start()

        self.engine = engine
        self.isRunning = true
    }

    public func stop() {
        guard isRunning || engine != nil else { return }
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        isRunning = false
    }
}
