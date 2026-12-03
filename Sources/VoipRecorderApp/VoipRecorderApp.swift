import Foundation
import SwiftUI
import VoipRecorderCore

@main
struct LineVoIPRecorderLauncher {
    @MainActor
    static func main() {
        if CommandLine.arguments.contains("--check-env") {
            EnvDiagnostics.run()
            exit(0)
        }
        if let idx = CommandLine.arguments.firstIndex(of: "--export-screenshots"),
           idx + 1 < CommandLine.arguments.count {
            let outputDir = CommandLine.arguments[idx + 1]
            do {
                try ScreenshotRenderer.export(to: outputDir)
                exit(0)
            } catch {
                fputs("Failed to export screenshots: \(error)\n", stderr)
                exit(1)
            }
        }
        LineVoIPRecorderSwiftUIApp.main()
    }
}

struct LineVoIPRecorderSwiftUIApp: App {
    private let coordinator = RecordingCoordinator()

    var body: some Scene {
        WindowGroup("LINE VoIP 錄音工具") {
            MainView(coordinator: coordinator)
                .frame(minWidth: 480, minHeight: 620)
        }
        .defaultSize(width: 520, height: 680)

        MenuBarExtra {
            MenuBarContentView(coordinator: coordinator)
        } label: {
            Image(systemName: coordinator.isRecording ? "record.circle.fill" : "waveform.circle")
                .symbolRenderingMode(.palette)
                .foregroundStyle(coordinator.isRecording ? .red : .primary)
        }
    }
}
