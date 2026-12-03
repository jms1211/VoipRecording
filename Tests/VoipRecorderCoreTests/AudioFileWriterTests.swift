import AVFoundation
import Foundation
import Testing
@testable import VoipRecorderCore

@Suite("AudioFileWriterTests")
struct AudioFileWriterTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoipRecorderTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func writeAndReadBackWAVDualChannel() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let writer = try AudioFileWriter(
            directory: dir,
            filenamePrefix: "TEST",
            channelMode: .dualChannelStereo,
            format: .wav,
            sampleRate: 48_000
        )

        let frames = 4800 // 100 ms
        let local = (0..<frames).map { 0.5 * sin(2.0 * Float.pi * 440.0 * Float($0) / 48_000.0) }
        let remote = (0..<frames).map { 0.25 * sin(2.0 * Float.pi * 880.0 * Float($0) / 48_000.0) }

        try writer.write(localSamples: local, remoteSamples: remote)
        writer.finish()

        #expect(FileManager.default.fileExists(atPath: writer.url.path))
        let reader = try AVAudioFile(forReading: writer.url)
        #expect(abs(reader.fileFormat.sampleRate - 48_000) < 1.0)
        #expect(reader.fileFormat.channelCount == 2)
        #expect(reader.length == AVAudioFramePosition(frames))

        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: AVAudioFrameCount(frames)))
        try reader.read(into: buffer)
        #expect(buffer.frameLength == AVAudioFrameCount(frames))

        let channelData = try #require(buffer.floatChannelData)
        let leftPeak = (0..<frames).map { abs(channelData[0][$0]) }.max() ?? 0
        let rightPeak = (0..<frames).map { abs(channelData[1][$0]) }.max() ?? 0
        #expect(leftPeak > 0.4)
        #expect(rightPeak > 0.2)
    }

    @Test func writeAndReadBackM4AMixedMono() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let writer = try AudioFileWriter(
            directory: dir,
            filenamePrefix: "TEST",
            channelMode: .mixedMono,
            format: .m4a,
            sampleRate: 48_000
        )

        let frames = 24_000 // 500 ms so AAC encoder emits packets
        let local = (0..<frames).map { 0.4 * sin(2.0 * Float.pi * 440.0 * Float($0) / 48_000.0) }
        let remote = [Float](repeating: 0, count: frames)

        try writer.write(localSamples: local, remoteSamples: remote)
        writer.finish()

        #expect(FileManager.default.fileExists(atPath: writer.url.path))
        let reader = try AVAudioFile(forReading: writer.url)
        #expect(abs(reader.fileFormat.sampleRate - 48_000) < 1.0)
        #expect(reader.fileFormat.channelCount == 1)
        #expect(reader.length > 20_000)
    }
}
