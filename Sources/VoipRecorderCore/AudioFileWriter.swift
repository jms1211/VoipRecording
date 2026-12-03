import AVFoundation
import Foundation

/// Writes 48 kHz Float32 audio frames to `.m4a` (AAC) or `.wav` (16-bit PCM) files on disk.
public final class AudioFileWriter: @unchecked Sendable {
    public let url: URL
    public let sampleRate: Double
    public let channelMode: RecordingChannelMode
    public let format: RecordingFileFormat

    private var audioFile: AVAudioFile?
    private let processingFormat: AVAudioFormat
    private var framesWritten: AVAudioFramePosition = 0

    public init(
        directory: URL,
        filenamePrefix: String = "LINE",
        channelMode: RecordingChannelMode,
        format: RecordingFileFormat,
        sampleRate: Double = 48_000,
        createdAt: Date = Date()
    ) throws {
        self.sampleRate = sampleRate
        self.channelMode = channelMode
        self.format = format

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw RecorderError.fileCreationFailed("無法建立資料夾 \(directory.path)：\(error.localizedDescription)")
        }

        let filename = Self.makeFilename(prefix: filenamePrefix, date: createdAt, extension: format.fileExtension)
        let fileURL = Self.uniqueFileURL(in: directory, preferredFilename: filename)
        self.url = fileURL

        let channels = AVAudioChannelCount(channelMode.channelCount)
        guard let procFmt = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: channels,
            interleaved: false
        ) else {
            throw RecorderError.fileCreationFailed("無法建立音訊處理格式")
        }
        self.processingFormat = procFmt

        let settings: [String: Any]
        switch format {
        case .m4a:
            settings = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: Int(channels),
                AVEncoderBitRateKey: 128_000
            ]
        case .wav:
            settings = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: Int(channels),
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
        }

        do {
            self.audioFile = try AVAudioFile(
                forWriting: fileURL,
                settings: settings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
        } catch {
            throw RecorderError.fileCreationFailed(error.localizedDescription)
        }
    }

    public var durationSeconds: TimeInterval {
        Double(framesWritten) / sampleRate
    }

    /// Writes aligned mono tracks (48 kHz) according to `channelMode`.
    public func write(localSamples: [Float], remoteSamples: [Float]) throws {
        guard let audioFile else { return }
        let frameCount = max(localSamples.count, remoteSamples.count)
        guard frameCount > 0 else { return }

        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: processingFormat,
            frameCapacity: AVAudioFrameCount(frameCount)
        ) else {
            throw RecorderError.fileCreationFailed("無法配置音訊緩衝區")
        }
        buffer.frameLength = AVAudioFrameCount(frameCount)

        guard let channelData = buffer.floatChannelData else {
            throw RecorderError.fileCreationFailed("無法存取緩衝區聲道資料")
        }

        switch channelMode {
        case .dualChannelStereo:
            let leftPtr = channelData[0]
            let rightPtr = channelData[1]
            for i in 0..<frameCount {
                leftPtr[i] = i < localSamples.count ? localSamples[i] : 0
                rightPtr[i] = i < remoteSamples.count ? remoteSamples[i] : 0
            }
        case .mixedMono:
            let mixed = AudioMixer.mixMono(local: localSamples, remote: remoteSamples)
            let monoPtr = channelData[0]
            for i in 0..<frameCount {
                monoPtr[i] = mixed[i]
            }
        }

        try audioFile.write(from: buffer)
        framesWritten += AVAudioFramePosition(frameCount)
    }

    /// Flushes and closes the audio file so M4A moov atoms and WAV headers are finalized.
    public func finish() {
        audioFile = nil
    }

    public static func makeFilename(prefix: String, date: Date, extension ext: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return "\(prefix)_\(formatter.string(from: date)).\(ext)"
    }

    private static func uniqueFileURL(in directory: URL, preferredFilename: String) -> URL {
        let candidate = directory.appendingPathComponent(preferredFilename)
        if !FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        let stem = candidate.deletingPathExtension().lastPathComponent
        let ext = candidate.pathExtension
        var index = 1
        while true {
            let next = directory.appendingPathComponent("\(stem)_\(index).\(ext)")
            if !FileManager.default.fileExists(atPath: next.path) {
                return next
            }
            index += 1
        }
    }
}
