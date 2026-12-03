import CoreAudio
import Foundation

/// A running process registered with Core Audio.
public struct AudioProcessInfo: Identifiable, Equatable, Hashable, Sendable {
    public let id: AudioObjectID
    public let pid: pid_t
    public let bundleID: String
    public let name: String
    public let isRunning: Bool
    public let isRunningInput: Bool
    public let isRunningOutput: Bool

    public init(
        id: AudioObjectID,
        pid: pid_t,
        bundleID: String,
        name: String,
        isRunning: Bool,
        isRunningInput: Bool,
        isRunningOutput: Bool
    ) {
        self.id = id
        self.pid = pid
        self.bundleID = bundleID
        self.name = name
        self.isRunning = isRunning
        self.isRunningInput = isRunningInput
        self.isRunningOutput = isRunningOutput
    }

    public var isLineProcess: Bool {
        Self.isLineBundleID(bundleID)
    }

    public static func isLineBundleID(_ bundleID: String) -> Bool {
        bundleID == "jp.naver.line.mac"
            || bundleID.hasPrefix("jp.naver.line.mac.")
            || bundleID.hasPrefix("LINE.")
    }
}

/// Which remote audio source to capture via Core Audio Process Tap.
public enum RecordingTarget: Equatable, Hashable, Sendable {
    case line
    case process(AudioProcessInfo)
    case systemAudio

    public var displayName: String {
        switch self {
        case .line:
            return "LINE (jp.naver.line.mac)"
        case .process(let info):
            return "\(info.name) (PID \(info.pid))"
        case .systemAudio:
            return "全部系統音訊（排除本程式）"
        }
    }
}

/// Output channel layout for recorded calls.
public enum RecordingChannelMode: String, CaseIterable, Identifiable, Sendable {
    case dualChannelStereo
    case mixedMono

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .dualChannelStereo:
            return "雙軌分聲道 (左:我 / 右:對方)"
        case .mixedMono:
            return "混音單聲道"
        }
    }

    public var channelCount: Int {
        switch self {
        case .dualChannelStereo: return 2
        case .mixedMono: return 1
        }
    }
}

/// Output audio file format.
public enum RecordingFileFormat: String, CaseIterable, Identifiable, Sendable {
    case m4a
    case wav

    public var id: String { rawValue }

    public var fileExtension: String { rawValue }

    public var displayName: String {
        switch self {
        case .m4a: return "M4A (AAC 128kbps)"
        case .wav: return "WAV (16-bit PCM)"
        }
    }
}

/// Configuration for a recording session.
public struct RecordingConfiguration: Equatable, Sendable {
    public var target: RecordingTarget
    public var channelMode: RecordingChannelMode
    public var fileFormat: RecordingFileFormat
    public var includeMicrophone: Bool
    public var outputDirectory: URL
    public var autoRecordOnLineCall: Bool
    public var transcriptLanguage: TranscriptLanguage
    public var autoTranscribeAfterRecording: Bool

    public init(
        target: RecordingTarget = .line,
        channelMode: RecordingChannelMode = .dualChannelStereo,
        fileFormat: RecordingFileFormat = .m4a,
        includeMicrophone: Bool = true,
        outputDirectory: URL = RecordingConfiguration.defaultOutputDirectory,
        autoRecordOnLineCall: Bool = false,
        transcriptLanguage: TranscriptLanguage = .zhTW,
        autoTranscribeAfterRecording: Bool = false
    ) {
        self.target = target
        self.channelMode = channelMode
        self.fileFormat = fileFormat
        self.includeMicrophone = includeMicrophone
        self.outputDirectory = outputDirectory
        self.autoRecordOnLineCall = autoRecordOnLineCall
        self.transcriptLanguage = transcriptLanguage
        self.autoTranscribeAfterRecording = autoTranscribeAfterRecording
    }

    public static var defaultOutputDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents")
        return docs.appendingPathComponent("LineVoIPRecordings", isDirectory: true)
    }
}

/// Normalized audio meter levels (0.0 ... 1.0).
public struct AudioLevels: Equatable, Sendable {
    public var localMic: Float
    public var remoteAudio: Float

    public init(localMic: Float = 0, remoteAudio: Float = 0) {
        self.localMic = localMic
        self.remoteAudio = remoteAudio
    }
}

/// Metadata for a saved recording on disk.
public struct RecordingItem: Identifiable, Equatable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let filename: String
    public let createdAt: Date
    public let duration: TimeInterval
    public let fileSize: Int64
    public let hasTranscript: Bool

    public init(
        url: URL,
        filename: String,
        createdAt: Date,
        duration: TimeInterval,
        fileSize: Int64,
        hasTranscript: Bool = false
    ) {
        self.url = url
        self.filename = filename
        self.createdAt = createdAt
        self.duration = duration
        self.fileSize = fileSize
        self.hasTranscript = hasTranscript
    }
}

/// Detected LINE application / VoIP call state.
public enum LineCallStatus: Equatable, Sendable {
    case notRunning
    case idle
    case inCall(processCount: Int)

    public var displayName: String {
        switch self {
        case .notRunning:
            return "LINE 未啟動"
        case .idle:
            return "LINE 待機中"
        case .inCall:
            return "LINE 通話中"
        }
    }
}

/// Typed errors surfaced to the UI and diagnostics.
public enum RecorderError: LocalizedError, Sendable {
    case unsupportedOS
    case microphonePermissionDenied
    case audioCapturePermissionDenied
    case targetProcessNotActive(String)
    case coreAudioError(operation: String, status: OSStatus)
    case invalidTapFormat
    case fileCreationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedOS:
            return "需要 macOS 14.2 或以上版本才能使用 Core Audio Process Tap。"
        case .microphonePermissionDenied:
            return "尚未取得麥克風權限，請在「系統設定 > 隱私權與安全性 > 麥克風」允許本程式存取。"
        case .audioCapturePermissionDenied:
            return "無法擷取系統／應用程式音訊，請確認已在「系統設定 > 隱私權與安全性 > 螢幕與系統音訊錄製」授權本程式。"
        case .targetProcessNotActive(let message):
            return message
        case .coreAudioError(let operation, let status):
            let fourCC = Self.fourCCString(status)
            return "Core Audio 失敗 (\(operation)): OSStatus \(status) (\(fourCC))。請確認已授權「系統音訊錄製」權限。"
        case .invalidTapFormat:
            return "無法讀取 Process Tap 的音訊格式。"
        case .fileCreationFailed(let reason):
            return "無法建立錄音檔案：\(reason)"
        }
    }

    private static func fourCCString(_ status: OSStatus) -> String {
        let n = UInt32(bitPattern: status)
        let bytes: [UInt8] = [
            UInt8((n >> 24) & 0xFF),
            UInt8((n >> 16) & 0xFF),
            UInt8((n >> 8) & 0xFF),
            UInt8(n & 0xFF)
        ]
        if bytes.allSatisfy({ $0 >= 32 && $0 <= 126 }) {
            return String(bytes: bytes, encoding: .ascii) ?? "\(status)"
        }
        return String(format: "0x%08X", n)
    }
}
