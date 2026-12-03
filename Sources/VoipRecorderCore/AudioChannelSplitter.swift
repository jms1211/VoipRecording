import AVFoundation
import Foundation

/// Represents a single-channel audio file ready for transcription.
public struct SplitChannelResult: Sendable {
    public let speaker: TranscriptSpeaker
    public let url: URL
    public let hasSignal: Bool
    public let isTemporary: Bool

    public init(speaker: TranscriptSpeaker, url: URL, hasSignal: Bool, isTemporary: Bool) {
        self.speaker = speaker
        self.url = url
        self.hasSignal = hasSignal
        self.isTemporary = isTemporary
    }
}

/// Splits dual-channel stereo call recordings (Left = local mic, Right = remote caller)
/// into temporary mono WAV files so each speaker can be transcribed independently.
public enum AudioChannelSplitter {
    private static let signalThreshold: Float = 0.001

    public static func splitIfStereo(url: URL) throws -> [SplitChannelResult] {
        let inputFile = try AVAudioFile(forReading: url)
        let totalFrames = Int(inputFile.length)
        guard totalFrames > 0 else {
            throw TranscriptionError.emptyAudioFile
        }

        let processingFormat = inputFile.processingFormat
        let channelCount = Int(processingFormat.channelCount)
        let sampleRate = processingFormat.sampleRate

        if channelCount <= 1 {
            let hasSignal = try checkMonoSignal(file: inputFile)
            return [
                SplitChannelResult(speaker: .mixed, url: url, hasSignal: hasSignal, isTemporary: false)
            ]
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LineVoIPSplit_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let leftURL = tempDir.appendingPathComponent("local.wav")
        let rightURL = tempDir.appendingPathComponent("remote.wav")

        guard let monoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw TranscriptionError.failed("無法建立單聲道音訊格式")
        }

        let wavSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]

        var leftFile: AVAudioFile? = try AVAudioFile(
            forWriting: leftURL,
            settings: wavSettings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        var rightFile: AVAudioFile? = try AVAudioFile(
            forWriting: rightURL,
            settings: wavSettings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )

        let chunkCapacity: AVAudioFrameCount = 8192
        guard let readBuffer = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: chunkCapacity),
              let leftBuffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: chunkCapacity),
              let rightBuffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: chunkCapacity) else {
            throw TranscriptionError.failed("無法配置音訊分割緩衝區")
        }

        var leftPeak: Float = 0
        var rightPeak: Float = 0

        while inputFile.framePosition < inputFile.length {
            try inputFile.read(into: readBuffer, frameCount: chunkCapacity)
            let framesRead = Int(readBuffer.frameLength)
            if framesRead == 0 { break }

            guard let srcChannels = readBuffer.floatChannelData,
                  let leftDst = leftBuffer.floatChannelData?[0],
                  let rightDst = rightBuffer.floatChannelData?[0] else {
                break
            }

            leftBuffer.frameLength = readBuffer.frameLength
            rightBuffer.frameLength = readBuffer.frameLength

            let srcL = srcChannels[0]
            let srcR = srcChannels[1]
            for i in 0..<framesRead {
                let l = srcL[i]
                let r = srcR[i]
                leftDst[i] = l
                rightDst[i] = r
                let absL = abs(l)
                let absR = abs(r)
                if absL > leftPeak { leftPeak = absL }
                if absR > rightPeak { rightPeak = absR }
            }

            try leftFile?.write(from: leftBuffer)
            try rightFile?.write(from: rightBuffer)
        }

        leftFile = nil
        rightFile = nil

        return [
            SplitChannelResult(
                speaker: .local,
                url: leftURL,
                hasSignal: leftPeak > signalThreshold,
                isTemporary: true
            ),
            SplitChannelResult(
                speaker: .remote,
                url: rightURL,
                hasSignal: rightPeak > signalThreshold,
                isTemporary: true
            )
        ]
    }

    public static func cleanupTemporaryFiles(_ results: [SplitChannelResult]) {
        let fm = FileManager.default
        var directoriesToRemove = Set<URL>()
        for item in results where item.isTemporary {
            directoriesToRemove.insert(item.url.deletingLastPathComponent())
            try? fm.removeItem(at: item.url)
        }
        for dir in directoriesToRemove {
            try? fm.removeItem(at: dir)
        }
    }

    private static func checkMonoSignal(file: AVAudioFile) throws -> Bool {
        let chunkCapacity: AVAudioFrameCount = 8192
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunkCapacity) else {
            return true
        }
        file.framePosition = 0
        defer { file.framePosition = 0 }

        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: chunkCapacity)
            let frames = Int(buffer.frameLength)
            if frames == 0 { break }
            if let data = buffer.floatChannelData?[0] {
                for i in 0..<frames where abs(data[i]) > signalThreshold {
                    return true
                }
            }
        }
        return false
    }
}
