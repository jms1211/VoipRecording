import AppKit
import AVFoundation
import Foundation
import Observation

/// Holds active capture & writing state on the consumer serial queue.
private final class RecordingSessionWorker: @unchecked Sendable {
    let remoteRingBuffer = AudioRingBuffer(capacity: 48_000 * 4)
    let micRingBuffer = AudioRingBuffer(capacity: 48_000 * 4)
    let processTap = ProcessTapCapture()
    let micCapture = MicrophoneCapture()
    let fileWriter: AudioFileWriter
    let includeMicrophone: Bool

    private let consumerQueue = DispatchQueue(label: "com.voiprecording.consumer", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var tickCount: Int = 0
    private var isStopped = false

    var onTelemetry: (@Sendable (_ duration: TimeInterval, _ levels: AudioLevels) -> Void)?
    var onError: (@Sendable (_ message: String) -> Void)?

    private let chunkFrames = 960 // 20 ms at 48 kHz
    private let maxQueueFrames = 9_600 // 200 ms drift guard

    init(fileWriter: AudioFileWriter, includeMicrophone: Bool) {
        self.fileWriter = fileWriter
        self.includeMicrophone = includeMicrophone
    }

    func start(target: RecordingTarget) throws {
        try processTap.start(target: target, into: remoteRingBuffer)
        if includeMicrophone {
            do {
                try micCapture.start(into: micRingBuffer)
            } catch {
                processTap.stop()
                throw error
            }
        }

        let source = DispatchSource.makeTimerSource(queue: consumerQueue)
        source.schedule(deadline: .now() + .milliseconds(20), repeating: .milliseconds(20), leeway: .milliseconds(2))
        source.setEventHandler { [weak self] in
            self?.drainAndWrite()
        }
        self.timer = source
        source.resume()
    }

    func stop() -> URL {
        consumerQueue.sync {
            guard !isStopped else { return }
            isStopped = true
            timer?.cancel()
            timer = nil
            micCapture.stop()
            processTap.stop()
            flushRemaining()
            fileWriter.finish()
        }
        return fileWriter.url
    }

    private func drainAndWrite() {
        guard !isStopped else { return }

        if remoteRingBuffer.availableToRead > maxQueueFrames {
            remoteRingBuffer.dropOldest(remoteRingBuffer.availableToRead - chunkFrames * 2)
        }
        if includeMicrophone && micRingBuffer.availableToRead > maxQueueFrames {
            micRingBuffer.dropOldest(micRingBuffer.availableToRead - chunkFrames * 2)
        }

        let remoteAvail = remoteRingBuffer.availableToRead
        let micAvail = includeMicrophone ? micRingBuffer.availableToRead : 0
        let targetFrames = min(chunkFrames, max(remoteAvail, micAvail))
        guard targetFrames > 0 else { return }

        var remoteSamples = remoteRingBuffer.read(count: min(targetFrames, remoteAvail))
        if remoteSamples.count < targetFrames {
            remoteSamples.append(contentsOf: repeatElement(0, count: targetFrames - remoteSamples.count))
        }

        var localSamples: [Float]
        if includeMicrophone {
            localSamples = micRingBuffer.read(count: min(targetFrames, micAvail))
            if localSamples.count < targetFrames {
                localSamples.append(contentsOf: repeatElement(0, count: targetFrames - localSamples.count))
            }
        } else {
            localSamples = [Float](repeating: 0, count: targetFrames)
        }

        do {
            try fileWriter.write(localSamples: localSamples, remoteSamples: remoteSamples)
        } catch {
            onError?(error.localizedDescription)
            return
        }

        tickCount += 1
        if tickCount % 3 == 0 { // ~16.6 Hz UI updates
            let levels = AudioLevels(
                localMic: includeMicrophone ? AudioMixer.computeNormalizedLevel(samples: localSamples) : 0,
                remoteAudio: AudioMixer.computeNormalizedLevel(samples: remoteSamples)
            )
            onTelemetry?(fileWriter.durationSeconds, levels)
        }
    }

    private func flushRemaining() {
        while remoteRingBuffer.availableToRead > 0 || (includeMicrophone && micRingBuffer.availableToRead > 0) {
            let remoteAvail = remoteRingBuffer.availableToRead
            let micAvail = includeMicrophone ? micRingBuffer.availableToRead : 0
            let targetFrames = min(chunkFrames, max(remoteAvail, micAvail))
            guard targetFrames > 0 else { break }

            var remoteSamples = remoteRingBuffer.read(count: min(targetFrames, remoteAvail))
            if remoteSamples.count < targetFrames {
                remoteSamples.append(contentsOf: repeatElement(0, count: targetFrames - remoteSamples.count))
            }
            var localSamples = includeMicrophone
                ? micRingBuffer.read(count: min(targetFrames, micAvail))
                : [Float](repeating: 0, count: targetFrames)
            if localSamples.count < targetFrames {
                localSamples.append(contentsOf: repeatElement(0, count: targetFrames - localSamples.count))
            }
            try? fileWriter.write(localSamples: localSamples, remoteSamples: remoteSamples)
        }
    }
}

/// Main-actor coordinator managing recording lifecycle, LINE call auto-detection, and saved files.
@MainActor
@Observable
public final class RecordingCoordinator {
    public var configuration = RecordingConfiguration() {
        didSet {
            if oldValue.autoRecordOnLineCall != configuration.autoRecordOnLineCall {
                if configuration.autoRecordOnLineCall {
                    startCallMonitoring()
                } else {
                    stopCallMonitoringIfUnused()
                }
            }
        }
    }

    public private(set) var isRecording = false
    public private(set) var recordingStartedByAutoDetect = false
    public private(set) var elapsedSeconds: TimeInterval = 0
    public private(set) var levels = AudioLevels()
    public private(set) var lineCallStatus: LineCallStatus = .notRunning
    public private(set) var availableProcesses: [AudioProcessInfo] = []
    public private(set) var recordings: [RecordingItem] = []
    public private(set) var playingURL: URL?
    public private(set) var micAuthorization: AVAuthorizationStatus = MicrophoneCapture.authorizationStatus()
    public private(set) var transcribingURL: URL?
    public private(set) var transcriptionStatusText: String?
    public var selectedTranscript: CallTranscript?
    public var selectedTranscriptAudioURL: URL?
    public var infoMessage: String?
    public var errorMessage: String?

    private let discovery: AudioProcessDiscovering
    private let callMonitor: LineCallMonitor
    private let transcriber: SpeechTranscribing
    private var activeWorker: RecordingSessionWorker?
    private var audioPlayer: AVAudioPlayer?
    private var playbackMonitorTask: Task<Void, Never>?

    public init(
        discovery: AudioProcessDiscovering = CoreAudioProcessDiscovery(),
        transcriber: SpeechTranscribing = NativeSpeechTranscriberService(),
        startMonitoring: Bool = true
    ) {
        self.discovery = discovery
        self.transcriber = transcriber
        self.callMonitor = LineCallMonitor(discovery: discovery)
        self.callMonitor.onStatusChange = { [weak self] status, transition in
            guard let self else { return }
            self.lineCallStatus = status
            self.handleCallTransition(transition)
        }
        if startMonitoring {
            refreshProcesses()
            refreshRecordings()
            startCallMonitoring()
        }
    }

    /// Populates sanitized demo data for documentation screenshot rendering only.
    public static func makeDemoPreview() -> RecordingCoordinator {
        struct EmptyDiscovery: AudioProcessDiscovering {
            func listAudioProcesses() -> [AudioProcessInfo] { [] }
            func isLineAppRunning() -> Bool { true }
        }
        let coordinator = RecordingCoordinator(
            discovery: EmptyDiscovery(),
            transcriber: NativeSpeechTranscriberService(),
            startMonitoring: false
        )
        coordinator.lineCallStatus = .inCall(processCount: 2)
        coordinator.isRecording = true
        coordinator.elapsedSeconds = 125
        coordinator.levels = AudioLevels(localMic: 0.68, remoteAudio: 0.54)
        coordinator.recordings = [
            RecordingItem(
                url: URL(fileURLWithPath: "/tmp/LINE_2026-12-03_10-30-00.m4a"),
                filename: "LINE_2026-12-03_10-30-00.m4a",
                createdAt: Date(timeIntervalSince1970: 1_764_729_000),
                duration: 312,
                fileSize: 5_120_000,
                hasTranscript: true
            ),
            RecordingItem(
                url: URL(fileURLWithPath: "/tmp/LINE_2026-12-02_18-15-20.wav"),
                filename: "LINE_2026-12-02_18-15-20.wav",
                createdAt: Date(timeIntervalSince1970: 1_764_670_520),
                duration: 145,
                fileSize: 27_840_000,
                hasTranscript: false
            )
        ]
        coordinator.selectedTranscript = CallTranscript(
            audioFilename: "LINE_2026-12-03_10-30-00.m4a",
            languageIdentifier: "zh-TW",
            createdAt: Date(timeIntervalSince1970: 1_764_729_350),
            segments: [
                TranscriptSegment(speaker: .local, startSeconds: 2, endSeconds: 6, text: "早安，今天我們來確認新版跨平台錄音工具的架構。"),
                TranscriptSegment(speaker: .remote, startSeconds: 7, endSeconds: 13, text: "好啊，macOS 用 Core Audio Process Tap，Windows 端用 WASAPI Process Loopback 對嗎？"),
                TranscriptSegment(speaker: .local, startSeconds: 14, endSeconds: 21, text: "沒錯，兩邊都免裝虛擬音效卡，而且直接存成左我右對方的雙軌檔案。"),
                TranscriptSegment(speaker: .remote, startSeconds: 22, endSeconds: 29, text: "這樣離線轉錄時就能精準區分雙方對話，還能直接匯出 Markdown 跟 SRT 字幕。")
            ]
        )
        return coordinator
    }

    public func refreshProcesses() {
        availableProcesses = discovery.listAudioProcesses()
        let lineRunning = discovery.isLineAppRunning()
        let lineActive = availableProcesses.filter { $0.isLineProcess && $0.isRunningInput && ($0.isRunningOutput || $0.isRunning) }
        if !lineActive.isEmpty {
            lineCallStatus = .inCall(processCount: lineActive.count)
        } else if lineRunning || availableProcesses.contains(where: \.isLineProcess) {
            lineCallStatus = .idle
        } else {
            lineCallStatus = .notRunning
        }
        micAuthorization = MicrophoneCapture.authorizationStatus()
    }

    public func refreshRecordings() {
        let dir = configuration.outputDirectory
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.creationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            recordings = []
            return
        }

        let supported = Set(["m4a", "wav"])
        let items: [RecordingItem] = urls.compactMap { url in
            guard supported.contains(url.pathExtension.lowercased()) else { return nil }
            let values = try? url.resourceValues(forKeys: [.creationDateKey, .fileSizeKey])
            let createdAt = values?.creationDate ?? Date.distantPast
            let fileSize = Int64(values?.fileSize ?? 0)
            let duration: TimeInterval
            if let file = try? AVAudioFile(forReading: url), file.fileFormat.sampleRate > 0 {
                duration = Double(file.length) / file.fileFormat.sampleRate
            } else {
                duration = 0
            }
            let hasTranscript = FileManager.default.fileExists(
                atPath: TranscriptStorage.jsonURL(for: url).path
            )
            return RecordingItem(
                url: url,
                filename: url.lastPathComponent,
                createdAt: createdAt,
                duration: duration,
                fileSize: fileSize,
                hasTranscript: hasTranscript
            )
        }
        recordings = items.sorted { $0.createdAt > $1.createdAt }
    }

    public func requestMicrophonePermissionIfNeeded() async -> Bool {
        let granted = await MicrophoneCapture.ensureAuthorization()
        micAuthorization = MicrophoneCapture.authorizationStatus()
        return granted
    }

    public func startRecording(autoTriggered: Bool = false) async {
        guard !isRecording else { return }
        errorMessage = nil

        if configuration.includeMicrophone {
            let granted = await requestMicrophonePermissionIfNeeded()
            if !granted {
                errorMessage = RecorderError.microphonePermissionDenied.localizedDescription
                return
            }
        }

        do {
            let writer = try AudioFileWriter(
                directory: configuration.outputDirectory,
                filenamePrefix: filePrefix(for: configuration.target),
                channelMode: configuration.channelMode,
                format: configuration.fileFormat
            )
            let worker = RecordingSessionWorker(
                fileWriter: writer,
                includeMicrophone: configuration.includeMicrophone
            )
            worker.onTelemetry = { [weak self] duration, levels in
                Task { @MainActor [weak self] in
                    guard let self, self.isRecording else { return }
                    self.elapsedSeconds = duration
                    self.levels = levels
                }
            }
            worker.onError = { [weak self] message in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.errorMessage = message
                    self.stopRecording()
                }
            }

            try worker.start(target: configuration.target)
            self.activeWorker = worker
            self.isRecording = true
            self.recordingStartedByAutoDetect = autoTriggered
            self.elapsedSeconds = 0
            self.levels = AudioLevels()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func stopRecording() {
        guard let worker = activeWorker else {
            isRecording = false
            recordingStartedByAutoDetect = false
            return
        }
        let savedURL = worker.stop()
        activeWorker = nil
        isRecording = false
        recordingStartedByAutoDetect = false
        levels = AudioLevels()
        refreshRecordings()

        if configuration.autoTranscribeAfterRecording,
           let item = recordings.first(where: { $0.url == savedURL }) {
            Task {
                await transcribe(item: item, force: true)
            }
        }
    }

    public func transcribe(item: RecordingItem, force: Bool = false) async {
        if !force, let cached = TranscriptStorage.load(for: item.url) {
            selectedTranscriptAudioURL = item.url
            selectedTranscript = cached
            return
        }
        guard transcribingURL == nil else {
            infoMessage = "目前已有另一份錄音正在進行語音轉文字，請稍候完成。"
            return
        }

        transcribingURL = item.url
        transcriptionStatusText = "準備轉錄 \(item.filename)..."
        defer {
            transcribingURL = nil
            transcriptionStatusText = nil
        }

        do {
            let language = configuration.transcriptLanguage
            let transcript = try await transcriber.transcribe(
                audioURL: item.url,
                language: language
            ) { [weak self] status in
                Task { @MainActor [weak self] in
                    self?.transcriptionStatusText = status
                }
            }
            refreshRecordings()
            selectedTranscriptAudioURL = item.url
            selectedTranscript = transcript
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func closeTranscriptSheet() {
        selectedTranscript = nil
        selectedTranscriptAudioURL = nil
    }

    public func copySelectedTranscriptToClipboard() {
        guard let transcript = selectedTranscript else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(transcript.toMarkdown(), forType: .string)
        infoMessage = "已將逐字稿（Markdown 格式）複製到剪貼簿。"
    }

    public func exportSelectedTranscriptSRT() {
        guard let transcript = selectedTranscript, let audioURL = selectedTranscriptAudioURL else { return }
        do {
            let srtURL = try TranscriptStorage.exportSRT(transcript, for: audioURL)
            NSWorkspace.shared.activateFileViewerSelecting([srtURL])
        } catch {
            errorMessage = "無法匯出 SRT：\(error.localizedDescription)"
        }
    }

    public func revealTranscriptInFinder() {
        guard let audioURL = selectedTranscriptAudioURL else { return }
        let mdURL = TranscriptStorage.markdownURL(for: audioURL)
        let target = FileManager.default.fileExists(atPath: mdURL.path) ? mdURL : audioURL
        NSWorkspace.shared.activateFileViewerSelecting([target])
    }

    public func togglePlayback(for item: RecordingItem) {
        if playingURL == item.url {
            stopPlayback()
            return
        }
        stopPlayback()
        do {
            let player = try AVAudioPlayer(contentsOf: item.url)
            player.prepareToPlay()
            player.play()
            audioPlayer = player
            playingURL = item.url

            playbackMonitorTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    guard let self else { return }
                    if self.audioPlayer?.isPlaying != true {
                        self.stopPlayback()
                        return
                    }
                }
            }
        } catch {
            errorMessage = "無法播放檔案：\(error.localizedDescription)"
        }
    }

    public func stopPlayback() {
        playbackMonitorTask?.cancel()
        playbackMonitorTask = nil
        audioPlayer?.stop()
        audioPlayer = nil
        playingURL = nil
    }

    public func revealInFinder(_ item: RecordingItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    public func openOutputDirectory() {
        try? FileManager.default.createDirectory(at: configuration.outputDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(configuration.outputDirectory)
    }

    public func deleteRecording(_ item: RecordingItem) {
        if playingURL == item.url {
            stopPlayback()
        }
        if selectedTranscriptAudioURL == item.url {
            closeTranscriptSheet()
        }
        do {
            try FileManager.default.removeItem(at: item.url)
            TranscriptStorage.deleteSidecars(for: item.url)
            refreshRecordings()
        } catch {
            errorMessage = "無法刪除檔案：\(error.localizedDescription)"
        }
    }

    public func openSystemPrivacySettings(audioCapture: Bool) {
        let anchor = audioCapture ? "Privacy_AudioCapture" : "Privacy_Microphone"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func startCallMonitoring() {
        callMonitor.start(pollIntervalSeconds: 0.5)
    }

    private func stopCallMonitoringIfUnused() {
        // Keep status indicator fresh while UI is open.
    }

    private func handleCallTransition(_ transition: Bool?) {
        guard configuration.autoRecordOnLineCall, let transition else { return }
        if transition {
            if !isRecording && configuration.target == .line {
                Task {
                    await startRecording(autoTriggered: true)
                }
            }
        } else if isRecording && recordingStartedByAutoDetect {
            stopRecording()
        }
    }

    private func filePrefix(for target: RecordingTarget) -> String {
        switch target {
        case .line:
            return "LINE"
        case .process(let info):
            let sanitized = info.name.replacingOccurrences(of: " ", with: "_")
            return sanitized.isEmpty ? "App" : sanitized
        case .systemAudio:
            return "SystemAudio"
        }
    }
}

/// Headless environment check helper invoked via `--check-env`.
public enum EnvDiagnostics {
    public static func run() {
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        print("LineVoIPRecorder Environment Check")
        print("macOS: \(osVersion)")

        if let outDev = CoreAudioProcessDiscovery.defaultOutputDeviceSummary() {
            print("Default Output: \(outDev.name) [UID: \(outDev.uid)]")
        } else {
            print("Default Output: (none)")
        }

        if let inDev = CoreAudioProcessDiscovery.defaultInputDeviceSummary() {
            print("Default Input: \(inDev.name) [UID: \(inDev.uid)]")
        } else {
            print("Default Input: (none)")
        }

        let discovery = CoreAudioProcessDiscovery()
        print("LINE App Running: \(discovery.isLineAppRunning())")
        let processes = discovery.listAudioProcesses()
        print("Core Audio Processes (\(processes.count)):")
        for proc in processes {
            print("  - \(proc.name) | pid=\(proc.pid) | bundle=\(proc.bundleID) | running=\(proc.isRunning) | in=\(proc.isRunningInput) | out=\(proc.isRunningOutput)")
        }

        final class Box: @unchecked Sendable { var text = "" }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            box.text = await NativeSpeechTranscriberService.diagnosticsSummary()
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 5.0)
        if !box.text.isEmpty {
            print(box.text)
        }
    }
}
