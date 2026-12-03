import AVFoundation
import Foundation
import Testing
@testable import VoipRecorderCore

@Suite("TranscriptTests")
struct TranscriptTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TranscriptTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func splitStereoFileSeparatesChannelsAndDetectsSilence() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let writer = try AudioFileWriter(
            directory: dir,
            filenamePrefix: "SPLIT",
            channelMode: .dualChannelStereo,
            format: .wav,
            sampleRate: 48_000
        )

        let frames = 4800
        let local = (0..<frames).map { 0.5 * sin(2.0 * Float.pi * 440.0 * Float($0) / 48_000.0) }
        let remote = [Float](repeating: 0, count: frames)
        try writer.write(localSamples: local, remoteSamples: remote)
        writer.finish()

        let split = try AudioChannelSplitter.splitIfStereo(url: writer.url)
        defer { AudioChannelSplitter.cleanupTemporaryFiles(split) }

        #expect(split.count == 2)
        let localSplit = try #require(split.first(where: { $0.speaker == .local }))
        let remoteSplit = try #require(split.first(where: { $0.speaker == .remote }))
        #expect(localSplit.hasSignal == true)
        #expect(remoteSplit.hasSignal == false)

        let leftReader = try AVAudioFile(forReading: localSplit.url)
        #expect(leftReader.fileFormat.channelCount == 1)
        #expect(leftReader.length == AVAudioFramePosition(frames))
    }

    @Test func splitStereoFileBothChannelsActive() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let writer = try AudioFileWriter(
            directory: dir,
            filenamePrefix: "SPLIT2",
            channelMode: .dualChannelStereo,
            format: .wav,
            sampleRate: 48_000
        )

        let frames = 4800
        let local = (0..<frames).map { 0.5 * sin(2.0 * Float.pi * 440.0 * Float($0) / 48_000.0) }
        let remote = (0..<frames).map { 0.4 * sin(2.0 * Float.pi * 880.0 * Float($0) / 48_000.0) }
        try writer.write(localSamples: local, remoteSamples: remote)
        writer.finish()

        let split = try AudioChannelSplitter.splitIfStereo(url: writer.url)
        defer { AudioChannelSplitter.cleanupTemporaryFiles(split) }

        #expect(split.count == 2)
        let allActive = split.allSatisfy(\.hasSignal)
        #expect(allActive)

        for channel in split {
            let reader = try AVAudioFile(forReading: channel.url)
            #expect(abs(reader.fileFormat.sampleRate - 48_000) < 1.0)
            #expect(reader.fileFormat.channelCount == 1)
            #expect(reader.length == AVAudioFramePosition(frames))
        }
    }

    @Test func mergeAndFormatMarkdownAndSRT() {
        let s1 = TranscriptSegment(speaker: .remote, startSeconds: 4.5, endSeconds: 7.0, text: " 明天下午三點嗎？ ")
        let s2 = TranscriptSegment(speaker: .local, startSeconds: 1.5, endSeconds: 4.25, text: "哈囉，我們約一下時間")
        let sEmpty = TranscriptSegment(speaker: .local, startSeconds: 2.0, endSeconds: 2.5, text: "   ")

        let merged = CallTranscript.merge(segments: [s1, sEmpty, s2])
        #expect(merged.count == 2)
        #expect(merged[0].speaker == .local)
        #expect(merged[1].speaker == .remote)
        #expect(merged[1].text == "明天下午三點嗎？")

        let transcript = CallTranscript(
            audioFilename: "LINE_2026-12-03_00-00-00.m4a",
            languageIdentifier: "zh-TW",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            segments: merged
        )

        let md = transcript.toMarkdown()
        #expect(md.contains("[00:00:01] **我**：哈囉，我們約一下時間"))
        #expect(md.contains("[00:00:04] **對方**：明天下午三點嗎？"))

        let srt = transcript.toSRT()
        #expect(srt.contains("1\n00:00:01,500 --> 00:00:04,250\n[我] 哈囉，我們約一下時間"))
        #expect(srt.contains("2\n00:00:04,500 --> 00:00:07,000\n[對方] 明天下午三點嗎？"))
    }

    @Test func transcriptSidecarPersistence() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let audioURL = dir.appendingPathComponent("LINE_sample.m4a")
        let transcript = CallTranscript(
            audioFilename: "LINE_sample.m4a",
            languageIdentifier: "zh-TW",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            segments: [
                TranscriptSegment(speaker: .local, startSeconds: 0.2, endSeconds: 1.8, text: "測試文字")
            ]
        )

        try TranscriptStorage.save(transcript, for: audioURL)
        let loaded = TranscriptStorage.load(for: audioURL)
        #expect(loaded == transcript)
        #expect(FileManager.default.fileExists(atPath: TranscriptStorage.markdownURL(for: audioURL).path))

        let srtURL = try TranscriptStorage.exportSRT(transcript, for: audioURL)
        let srtContents = try String(contentsOf: srtURL, encoding: .utf8)
        #expect(srtContents.contains("[我] 測試文字"))

        TranscriptStorage.deleteSidecars(for: audioURL)
        #expect(TranscriptStorage.load(for: audioURL) == nil)
    }
}
