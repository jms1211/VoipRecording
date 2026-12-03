import AVFoundation
import CoreMedia
import Foundation
import Speech

/// Abstraction for transcribing a recorded audio file into a two-speaker `CallTranscript`.
public protocol SpeechTranscribing: Sendable {
    func transcribe(
        audioURL: URL,
        language: TranscriptLanguage,
        onStatus: (@Sendable (String) -> Void)?
    ) async throws -> CallTranscript
}

/// Uses Apple's macOS 26+ on-device `SpeechAnalyzer` + `SpeechTranscriber` to transcribe
/// dual-channel recordings (Left = 我, Right = 對方) completely offline.
public struct NativeSpeechTranscriberService: SpeechTranscribing {
    public init() {}

    public func transcribe(
        audioURL: URL,
        language: TranscriptLanguage,
        onStatus: (@Sendable (String) -> Void)? = nil
    ) async throws -> CallTranscript {
        guard #available(macOS 26.0, *) else {
            throw TranscriptionError.unsupportedOS
        }

        guard SpeechTranscriber.isAvailable else {
            throw TranscriptionError.speechTranscriberUnavailable
        }

        onStatus?("正在檢查 \(language.displayName) 離線語音模型...")

        guard let resolvedLocale = await SpeechTranscriber.supportedLocale(equivalentTo: language.locale) else {
            throw TranscriptionError.unsupportedLocale(language.rawValue)
        }

        let reserved = await AssetInventory.reservedLocales
        if !reserved.contains(where: { $0.identifier == resolvedLocale.identifier }) {
            _ = try? await AssetInventory.reserve(locale: resolvedLocale)
        }

        let probeTranscriber = SpeechTranscriber(
            locale: resolvedLocale,
            transcriptionOptions: [],
            reportingOptions: [],
            attributeOptions: [.audioTimeRange]
        )

        let assetStatus = await AssetInventory.status(forModules: [probeTranscriber])
        switch assetStatus {
        case .unsupported:
            throw TranscriptionError.unsupportedLocale(language.rawValue)
        case .installed:
            break
        case .supported, .downloading:
            onStatus?("正在下載系統離線語音模型（首次使用約需數十秒）...")
            if let installRequest = try await AssetInventory.assetInstallationRequest(supporting: [probeTranscriber]) {
                try await installRequest.downloadAndInstall()
            }
        @unknown default:
            break
        }

        onStatus?("正在分離雙聲道音軌...")
        let splitChannels = try AudioChannelSplitter.splitIfStereo(url: audioURL)
        defer {
            AudioChannelSplitter.cleanupTemporaryFiles(splitChannels)
        }

        var collectedSegments: [TranscriptSegment] = []
        let activeChannels = splitChannels.filter(\.hasSignal)

        for channel in activeChannels {
            onStatus?("正在轉錄「\(channel.speaker.displayName)」音軌...")
            let channelSegments = try await transcribeSingleChannel(
                audioURL: channel.url,
                speaker: channel.speaker,
                locale: resolvedLocale
            )
            collectedSegments.append(contentsOf: channelSegments)
        }

        let merged = CallTranscript.merge(segments: collectedSegments)
        let transcript = CallTranscript(
            audioFilename: audioURL.lastPathComponent,
            languageIdentifier: resolvedLocale.identifier,
            createdAt: Date(),
            segments: merged
        )

        try TranscriptStorage.save(transcript, for: audioURL)
        return transcript
    }

    @available(macOS 26.0, *)
    private func transcribeSingleChannel(
        audioURL: URL,
        speaker: TranscriptSpeaker,
        locale: Locale
    ) async throws -> [TranscriptSegment] {
        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [],
            attributeOptions: [.audioTimeRange]
        )

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let resultsSequence = transcriber.results

        let collectorTask = Task<[TranscriptSegment], Error> {
            var segments: [TranscriptSegment] = []
            for try await result in resultsSequence {
                guard result.isFinal else { continue }
                let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }

                let rawStart = CMTimeGetSeconds(result.range.start)
                let rawEnd = CMTimeGetSeconds(CMTimeRangeGetEnd(result.range))
                let start = (rawStart.isFinite && rawStart >= 0) ? rawStart : 0
                let end = (rawEnd.isFinite && rawEnd >= start) ? rawEnd : start

                segments.append(TranscriptSegment(
                    speaker: speaker,
                    startSeconds: start,
                    endSeconds: end,
                    text: text
                ))
            }
            return segments
        }

        do {
            let audioFile = try AVAudioFile(forReading: audioURL)
            let lastSample = try await analyzer.analyzeSequence(from: audioFile)
            if let lastSample {
                try await analyzer.finalizeAndFinish(through: lastSample)
            } else {
                try await analyzer.finalizeAndFinishThroughEndOfInput()
            }
            return try await collectorTask.value
        } catch {
            collectorTask.cancel()
            await analyzer.cancelAndFinishNow()
            throw TranscriptionError.failed(error.localizedDescription)
        }
    }

    public static func diagnosticsSummary() async -> String {
        guard #available(macOS 26.0, *) else {
            return "SpeechTranscriber: unsupported (requires macOS 26+)"
        }
        let available = SpeechTranscriber.isAvailable
        let installed = await SpeechTranscriber.installedLocales.map(\.identifier).sorted()
        let zhSupported = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "zh-TW"))
        return [
            "SpeechTranscriber Available: \(available)",
            "SpeechTranscriber zh-TW Supported: \(zhSupported?.identifier ?? "none")",
            "SpeechTranscriber Installed Locales (\(installed.count)): \(installed.joined(separator: ", "))"
        ].joined(separator: "\n")
    }
}
