import AVFoundation
import SwiftUI
import VoipRecorderCore

struct MainView: View {
    @Bindable var coordinator: RecordingCoordinator

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerSection
                targetAndOptionsSection
                meterAndActionSection
                recordingsSection
            }
            .padding(20)
        }
        .alert("提示", isPresented: Binding(
            get: { coordinator.errorMessage != nil || coordinator.infoMessage != nil },
            set: {
                if !$0 {
                    coordinator.errorMessage = nil
                    coordinator.infoMessage = nil
                }
            }
        )) {
            Button("確定", role: .cancel) {
                coordinator.errorMessage = nil
                coordinator.infoMessage = nil
            }
        } message: {
            Text(coordinator.errorMessage ?? coordinator.infoMessage ?? "")
        }
        .sheet(isPresented: Binding(
            get: { coordinator.selectedTranscript != nil },
            set: { if !$0 { coordinator.closeTranscriptSheet() } }
        )) {
            if let transcript = coordinator.selectedTranscript {
                TranscriptSheetView(
                    transcript: transcript,
                    isRetranscribing: coordinator.transcribingURL == coordinator.selectedTranscriptAudioURL,
                    onCopy: { coordinator.copySelectedTranscriptToClipboard() },
                    onExportSRT: { coordinator.exportSelectedTranscriptSRT() },
                    onRevealFinder: { coordinator.revealTranscriptInFinder() },
                    onRetranscribe: {
                        if let url = coordinator.selectedTranscriptAudioURL,
                           let item = coordinator.recordings.first(where: { $0.url == url }) {
                            Task { await coordinator.transcribe(item: item, force: true) }
                        }
                    },
                    onClose: { coordinator.closeTranscriptSheet() }
                )
            }
        }
    }

    private var headerSection: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("LINE VoIP 錄音工具")
                    .font(.title2.bold())
                HStack(spacing: 8) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 9, height: 9)
                    Text(coordinator.lineCallStatus.displayName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if coordinator.isRecording {
                        Text("• 錄音中 \(formatDuration(coordinator.elapsedSeconds))")
                            .font(.subheadline.monospacedDigit().bold())
                            .foregroundStyle(.red)
                    }
                }
            }

            Spacer()

            Button {
                coordinator.refreshProcesses()
                coordinator.refreshRecordings()
            } label: {
                Label("重新整理", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
        }
    }

    private var targetAndOptionsSection: some View {
        GroupBox("錄音設定") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("擷取對象", selection: $coordinator.configuration.target) {
                    Text("LINE (jp.naver.line.mac)").tag(RecordingTarget.line)
                    Text("全部系統音訊（排除本程式）").tag(RecordingTarget.systemAudio)
                    if !coordinator.availableProcesses.isEmpty {
                        Divider()
                        ForEach(coordinator.availableProcesses) { proc in
                            Text("\(proc.name) (\(proc.bundleID.isEmpty ? "PID \(proc.pid)" : proc.bundleID))")
                                .tag(RecordingTarget.process(proc))
                        }
                    }
                }
                .disabled(coordinator.isRecording)

                Picker("聲道模式", selection: $coordinator.configuration.channelMode) {
                    ForEach(RecordingChannelMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .disabled(coordinator.isRecording)

                Picker("檔案格式", selection: $coordinator.configuration.fileFormat) {
                    ForEach(RecordingFileFormat.allCases) { fmt in
                        Text(fmt.displayName).tag(fmt)
                    }
                }
                .disabled(coordinator.isRecording)

                Toggle("同時錄製本地麥克風", isOn: $coordinator.configuration.includeMicrophone)
                    .disabled(coordinator.isRecording)

                Toggle("自動偵測 LINE 通話並開始／停止錄音", isOn: $coordinator.configuration.autoRecordOnLineCall)

                Picker("逐字稿語言", selection: $coordinator.configuration.transcriptLanguage) {
                    ForEach(TranscriptLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }

                Toggle("錄音結束後自動產生逐字稿（Apple 原生離線）", isOn: $coordinator.configuration.autoTranscribeAfterRecording)

                HStack(spacing: 10) {
                    Button("麥克風權限設定") {
                        coordinator.openSystemPrivacySettings(audioCapture: false)
                    }
                    .buttonStyle(.link)
                    .font(.caption)

                    Button("系統音訊錄製權限設定") {
                        coordinator.openSystemPrivacySettings(audioCapture: true)
                    }
                    .buttonStyle(.link)
                    .font(.caption)

                    Spacer()

                    Button("開啟錄音資料夾") {
                        coordinator.openOutputDirectory()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }
            .padding(6)
        }
    }

    private var meterAndActionSection: some View {
        GroupBox("即時音量與控制") {
            VStack(spacing: 12) {
                AudioMeterRow(
                    title: "本地麥克風 (左聲道)",
                    level: coordinator.levels.localMic,
                    isEnabled: coordinator.configuration.includeMicrophone
                )
                AudioMeterRow(
                    title: "遠端音訊 (右聲道)",
                    level: coordinator.levels.remoteAudio,
                    isEnabled: true
                )

                HStack(spacing: 12) {
                    Button {
                        if coordinator.isRecording {
                            coordinator.stopRecording()
                        } else {
                            Task {
                                await coordinator.startRecording()
                            }
                        }
                    } label: {
                        HStack {
                            Image(systemName: coordinator.isRecording ? "stop.fill" : "record.circle")
                            Text(coordinator.isRecording ? "停止錄音" : "開始錄音")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(coordinator.isRecording ? .red : .accentColor)
                }
            }
            .padding(6)
        }
    }

    private var recordingsSection: some View {
        GroupBox("已儲存錄音 (\(coordinator.recordings.count))") {
            VStack(alignment: .leading, spacing: 10) {
                if let statusText = coordinator.transcriptionStatusText {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(statusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 6)
                    .padding(.top, 4)
                }

                if coordinator.recordings.isEmpty {
                    ContentUnavailableView(
                        "尚無錄音檔案",
                        systemImage: "waveform",
                        description: Text("按下「開始錄音」後，檔案將儲存於 Documents/LineVoIPRecordings。")
                    )
                    .frame(maxWidth: .infinity, minHeight: 140)
                } else {
                    VStack(spacing: 8) {
                        ForEach(coordinator.recordings) { item in
                            HStack(spacing: 10) {
                                Button {
                                    coordinator.togglePlayback(for: item)
                                } label: {
                                    Image(systemName: coordinator.playingURL == item.url ? "stop.circle.fill" : "play.circle.fill")
                                        .font(.title2)
                                }
                                .buttonStyle(.plain)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(item.filename)
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                        if item.hasTranscript {
                                            Text("逐字稿")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.accentColor.opacity(0.15))
                                                .foregroundStyle(Color.accentColor)
                                                .clipShape(RoundedRectangle(cornerRadius: 4))
                                        }
                                    }
                                    Text("\(formatDuration(item.duration))  •  \(formatBytes(item.fileSize))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                if coordinator.transcribingURL == item.url {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Button {
                                        Task {
                                            await coordinator.transcribe(item: item)
                                        }
                                    } label: {
                                        Image(systemName: item.hasTranscript ? "doc.text.fill" : "text.quote")
                                    }
                                    .buttonStyle(.borderless)
                                    .help(item.hasTranscript ? "檢視逐字稿" : "語音轉文字")
                                }

                                Button {
                                    coordinator.revealInFinder(item)
                                } label: {
                                    Image(systemName: "folder")
                                }
                                .buttonStyle(.borderless)
                                .help("在 Finder 中顯示")

                                Button(role: .destructive) {
                                    coordinator.deleteRecording(item)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .help("刪除錄音")
                            }
                            .padding(.vertical, 4)
                            if item.id != coordinator.recordings.last?.id {
                                Divider()
                            }
                        }
                    }
                    .padding(6)
                }
            }
        }
    }

    private var statusColor: Color {
        switch coordinator.lineCallStatus {
        case .notRunning: return .gray
        case .idle: return .orange
        case .inCall: return .green
        }
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return String(format: "%02d:%02d:%02d", h, m, s)
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

struct AudioMeterRow: View {
    let title: String
    let level: Float
    let isEnabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(isEnabled ? .primary : .secondary)
                Spacer()
                Text(isEnabled ? "\(Int(level * 100))%" : "已停用")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.secondary.opacity(0.2))
                    RoundedRectangle(cornerRadius: 4)
                        .fill(level > 0.85 ? Color.red : (level > 0.6 ? Color.orange : Color.green))
                        .frame(width: max(0, geo.size.width * CGFloat(isEnabled ? level : 0)))
                        .animation(.linear(duration: 0.06), value: level)
                }
            }
            .frame(height: 8)
        }
    }
}

struct MenuBarContentView: View {
    @Bindable var coordinator: RecordingCoordinator
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(coordinator.lineCallStatus.displayName)
                .font(.caption)
                .foregroundStyle(.secondary)

            if coordinator.isRecording {
                Button("停止錄音") {
                    coordinator.stopRecording()
                }
            } else {
                Button("開始錄音 (\(coordinator.configuration.target.displayName))") {
                    Task {
                        await coordinator.startRecording()
                    }
                }
            }

            Divider()

            Button("開啟主視窗") {
                NSApp.activate(ignoringOtherApps: true)
                if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
                    window.makeKeyAndOrderFront(nil)
                }
            }

            Button("開啟錄音資料夾") {
                coordinator.openOutputDirectory()
            }

            Divider()

            Button("結束程式") {
                NSApplication.shared.terminate(nil)
            }
        }
        .padding(4)
    }
}

struct TranscriptSheetView: View {
    let transcript: CallTranscript
    let isRetranscribing: Bool
    let onCopy: () -> Void
    let onExportSRT: () -> Void
    let onRevealFinder: () -> Void
    let onRetranscribe: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("通話逐字稿")
                        .font(.title3.bold())
                    Text("\(transcript.audioFilename) • \(transcript.languageIdentifier) • \(transcript.segments.count) 段")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("關閉", action: onClose)
                    .keyboardShortcut(.cancelAction)
            }

            HStack(spacing: 8) {
                Button("複製 Markdown", action: onCopy)
                    .buttonStyle(.bordered)
                Button("匯出 SRT 字幕", action: onExportSRT)
                    .buttonStyle(.bordered)
                Button("在 Finder 顯示", action: onRevealFinder)
                    .buttonStyle(.bordered)
                Spacer()
                Button(action: onRetranscribe) {
                    if isRetranscribing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("重新轉錄", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(isRetranscribing)
            }

            Divider()

            if transcript.segments.isEmpty {
                ContentUnavailableView(
                    "未偵測到語音內容",
                    systemImage: "waveform.slash",
                    description: Text("此錄音檔沒有足夠清晰的語音，或所選語言與通話內容不符。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(transcript.segments) { segment in
                            HStack(alignment: .top, spacing: 10) {
                                Text(CallTranscript.formatHMS(segment.startSeconds))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 60, alignment: .leading)

                                Text(segment.speaker.displayName)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(speakerColor(segment.speaker).opacity(0.16))
                                    .foregroundStyle(speakerColor(segment.speaker))
                                    .clipShape(RoundedRectangle(cornerRadius: 5))

                                Text(segment.text)
                                    .font(.body)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 560, minHeight: 460)
    }

    private func speakerColor(_ speaker: TranscriptSpeaker) -> Color {
        switch speaker {
        case .local: return .blue
        case .remote: return .green
        case .mixed: return .secondary
        }
    }
}
