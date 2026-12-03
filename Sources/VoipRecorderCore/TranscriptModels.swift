import Foundation

/// Speaker label derived from our dual-channel stereo recording layout.
public enum TranscriptSpeaker: String, Codable, Sendable, Comparable {
    case local
    case remote
    case mixed

    public var displayName: String {
        switch self {
        case .local: return "我"
        case .remote: return "對方"
        case .mixed: return "對話"
        }
    }

    private var sortOrder: Int {
        switch self {
        case .local: return 0
        case .remote: return 1
        case .mixed: return 2
        }
    }

    public static func < (lhs: TranscriptSpeaker, rhs: TranscriptSpeaker) -> Bool {
        lhs.sortOrder < rhs.sortOrder
    }
}

/// Supported speech-to-text languages for native transcription.
public enum TranscriptLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case zhTW = "zh-TW"
    case enUS = "en-US"
    case jaJP = "ja-JP"
    case zhCN = "zh-CN"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .zhTW: return "繁體中文 (台灣)"
        case .enUS: return "English (US)"
        case .jaJP: return "日本語"
        case .zhCN: return "簡體中文"
        }
    }

    public var locale: Locale {
        Locale(identifier: rawValue)
    }
}

/// A single timestamped utterance from a recording channel.
public struct TranscriptSegment: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public let speaker: TranscriptSpeaker
    public let startSeconds: TimeInterval
    public let endSeconds: TimeInterval
    public let text: String

    public init(
        id: UUID = UUID(),
        speaker: TranscriptSpeaker,
        startSeconds: TimeInterval,
        endSeconds: TimeInterval,
        text: String
    ) {
        self.id = id
        self.speaker = speaker
        self.startSeconds = max(0, startSeconds)
        self.endSeconds = max(max(0, startSeconds), endSeconds)
        self.text = text
    }
}

/// Complete merged transcript for a recorded call.
public struct CallTranscript: Equatable, Codable, Sendable {
    public let audioFilename: String
    public let languageIdentifier: String
    public let createdAt: Date
    public let segments: [TranscriptSegment]

    public init(
        audioFilename: String,
        languageIdentifier: String,
        createdAt: Date = Date(),
        segments: [TranscriptSegment]
    ) {
        self.audioFilename = audioFilename
        self.languageIdentifier = languageIdentifier
        self.createdAt = createdAt
        self.segments = segments
    }

    /// Filters empty/whitespace-only segments and sorts chronologically across speakers.
    public static func merge(segments: [TranscriptSegment]) -> [TranscriptSegment] {
        segments
            .compactMap { seg -> TranscriptSegment? in
                let trimmed = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                return TranscriptSegment(
                    id: seg.id,
                    speaker: seg.speaker,
                    startSeconds: seg.startSeconds,
                    endSeconds: seg.endSeconds,
                    text: trimmed
                )
            }
            .sorted { lhs, rhs in
                if abs(lhs.startSeconds - rhs.startSeconds) > 0.001 {
                    return lhs.startSeconds < rhs.startSeconds
                }
                if abs(lhs.endSeconds - rhs.endSeconds) > 0.001 {
                    return lhs.endSeconds < rhs.endSeconds
                }
                return lhs.speaker < rhs.speaker
            }
    }

    public func toMarkdown() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"

        var lines: [String] = [
            "# 通話逐字稿 — \(audioFilename)",
            "",
            "- 語言：`\(languageIdentifier)`",
            "- 產生時間：\(formatter.string(from: createdAt))",
            "- 段落數：\(segments.count)",
            ""
        ]

        if segments.isEmpty {
            lines.append("_（未偵測到語音內容）_")
        } else {
            for seg in segments {
                lines.append("[\(Self.formatHMS(seg.startSeconds))] **\(seg.speaker.displayName)**：\(seg.text)")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public func toPlainText() -> String {
        segments.map { seg in
            "[\(Self.formatHMS(seg.startSeconds))] \(seg.speaker.displayName): \(seg.text)"
        }.joined(separator: "\n")
    }

    public func toSRT() -> String {
        guard !segments.isEmpty else { return "" }
        var blocks: [String] = []
        blocks.reserveCapacity(segments.count)

        for (index, seg) in segments.enumerated() {
            let end = max(seg.endSeconds, seg.startSeconds + 0.5)
            let block = [
                "\(index + 1)",
                "\(Self.formatSRTTime(seg.startSeconds)) --> \(Self.formatSRTTime(end))",
                "[\(seg.speaker.displayName)] \(seg.text)"
            ].joined(separator: "\n")
            blocks.append(block)
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    public static func formatHMS(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return String(format: "%02d:%02d:%02d", h, m, s)
    }

    public static func formatSRTTime(_ seconds: TimeInterval) -> String {
        let clampedMs = max(0, Int((seconds * 1000.0).rounded()))
        let ms = clampedMs % 1000
        let totalSeconds = clampedMs / 1000
        let s = totalSeconds % 60
        let m = (totalSeconds / 60) % 60
        let h = totalSeconds / 3600
        return String(format: "%02d:%02d:%02d,%03d", h, m, s, ms)
    }
}

/// Persists transcript sidecars (`.transcript.json`, `.md`, `.srt`) next to recorded audio files.
public enum TranscriptStorage {
    public static func jsonURL(for audioURL: URL) -> URL {
        let dir = audioURL.deletingLastPathComponent()
        let stem = audioURL.deletingPathExtension().lastPathComponent
        return dir.appendingPathComponent("\(stem).transcript.json")
    }

    public static func markdownURL(for audioURL: URL) -> URL {
        let dir = audioURL.deletingLastPathComponent()
        let stem = audioURL.deletingPathExtension().lastPathComponent
        return dir.appendingPathComponent("\(stem).md")
    }

    public static func srtURL(for audioURL: URL) -> URL {
        let dir = audioURL.deletingLastPathComponent()
        let stem = audioURL.deletingPathExtension().lastPathComponent
        return dir.appendingPathComponent("\(stem).srt")
    }

    public static func save(_ transcript: CallTranscript, for audioURL: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let jsonData = try encoder.encode(transcript)
        try jsonData.write(to: jsonURL(for: audioURL), options: .atomic)

        let markdown = transcript.toMarkdown()
        try markdown.write(to: markdownURL(for: audioURL), atomically: true, encoding: .utf8)
    }

    public static func load(for audioURL: URL) -> CallTranscript? {
        let url = jsonURL(for: audioURL)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(CallTranscript.self, from: data)
    }

    @discardableResult
    public static func exportSRT(_ transcript: CallTranscript, for audioURL: URL) throws -> URL {
        let url = srtURL(for: audioURL)
        try transcript.toSRT().write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    public static func deleteSidecars(for audioURL: URL) {
        let fm = FileManager.default
        for sidecar in [jsonURL(for: audioURL), markdownURL(for: audioURL), srtURL(for: audioURL)] {
            if fm.fileExists(atPath: sidecar.path) {
                try? fm.removeItem(at: sidecar)
            }
        }
    }
}

/// Errors produced by native speech-to-text transcription.
public enum TranscriptionError: LocalizedError, Sendable {
    case unsupportedOS
    case speechTranscriberUnavailable
    case unsupportedLocale(String)
    case emptyAudioFile
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedOS:
            return "原生語音轉文字（SpeechTranscriber）需要 macOS 26.0 或以上版本。"
        case .speechTranscriberUnavailable:
            return "目前系統環境不支援 Apple SpeechTranscriber 離線語音辨識。"
        case .unsupportedLocale(let localeID):
            return "系統語音模型尚未支援語言 \(localeID)。"
        case .emptyAudioFile:
            return "錄音檔案沒有可辨識的音訊資料。"
        case .failed(let reason):
            return "語音轉文字失敗：\(reason)"
        }
    }
}
