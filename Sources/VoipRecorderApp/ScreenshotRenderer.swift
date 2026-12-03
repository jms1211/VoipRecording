import AppKit
import Foundation
import SwiftUI
import VoipRecorderCore

@MainActor
enum ScreenshotRenderer {
    static func export(to directoryPath: String) throws {
        let dirURL = URL(fileURLWithPath: directoryPath, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let coordinator = RecordingCoordinator.makeDemoPreview()

        try renderView(
            MainView(coordinator: coordinator)
                .frame(width: 520, height: 730)
                .background(Color(nsColor: .windowBackgroundColor)),
            size: CGSize(width: 520, height: 730),
            to: dirURL.appendingPathComponent("macos-main.png")
        )

        if let transcript = coordinator.selectedTranscript {
            try renderView(
                TranscriptSheetView(
                    transcript: transcript,
                    isRetranscribing: false,
                    onCopy: {},
                    onExportSRT: {},
                    onRevealFinder: {},
                    onRetranscribe: {},
                    onClose: {}
                )
                .frame(width: 580, height: 420)
                .background(Color(nsColor: .windowBackgroundColor)),
                size: CGSize(width: 580, height: 420),
                to: dirURL.appendingPathComponent("macos-transcript.png")
            )
        }

        print("Exported screenshots to \(dirURL.path)")
    }

    private static func renderView<V: View>(_ view: V, size: CGSize, to url: URL) throws {
        let hostingView = NSHostingView(rootView: view)
        hostingView.frame = CGRect(origin: .zero, size: size)

        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = hostingView
        window.layoutIfNeeded()
        hostingView.layoutSubtreeIfNeeded()

        guard let rep = hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds) else {
            throw NSError(domain: "ScreenshotRenderer", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
        }
        hostingView.cacheDisplay(in: hostingView.bounds, to: rep)

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "ScreenshotRenderer", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
        }
        try pngData.write(to: url, options: .atomic)
    }
}
