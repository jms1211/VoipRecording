import CoreAudio
import Foundation
import Testing
@testable import VoipRecorderCore

@Suite("CallDetectorTests")
struct CallDetectorTests {
    private func makeLineProcess(input: Bool, output: Bool) -> AudioProcessInfo {
        AudioProcessInfo(
            id: AudioObjectID(101),
            pid: 4242,
            bundleID: "jp.naver.line.mac",
            name: "LINE",
            isRunning: input || output,
            isRunningInput: input,
            isRunningOutput: output
        )
    }

    @Test func lineBundleIDMatching() {
        #expect(AudioProcessInfo.isLineBundleID("jp.naver.line.mac"))
        #expect(AudioProcessInfo.isLineBundleID("jp.naver.line.mac.LineCall"))
        #expect(AudioProcessInfo.isLineBundleID("LINE.AudioService"))
        #expect(AudioProcessInfo.isLineBundleID("LINE.MediaService"))
        #expect(!AudioProcessInfo.isLineBundleID("com.apple.Safari"))
    }

    @Test func debounceStartAndStopTransitions() {
        var sm = LineCallStateMachine(startDebounceSeconds: 1.5, stopDebounceSeconds: 3.0)
        let t0 = Date(timeIntervalSince1970: 1000)

        // Not running
        let r0 = sm.evaluate(processes: [], isLineAppRunning: false, at: t0)
        #expect(r0.status == .notRunning)
        #expect(r0.callTransition == nil)

        // Idle (LINE running, only output or no audio)
        let r1 = sm.evaluate(processes: [makeLineProcess(input: false, output: true)], isLineAppRunning: true, at: t0.addingTimeInterval(1))
        #expect(r1.status == .idle)
        #expect(r1.callTransition == nil)

        // Active call signal begins at t=2.0 -> not yet debounced at t=3.0
        let active = [makeLineProcess(input: true, output: true)]
        let r2 = sm.evaluate(processes: active, isLineAppRunning: true, at: t0.addingTimeInterval(2.0))
        #expect(r2.status == .idle)
        #expect(r2.callTransition == nil)

        let r3 = sm.evaluate(processes: active, isLineAppRunning: true, at: t0.addingTimeInterval(3.0))
        #expect(r3.status == .idle)
        #expect(r3.callTransition == nil)

        // At t=3.6 (>= 1.5s active) -> transitions to inCall
        let r4 = sm.evaluate(processes: active, isLineAppRunning: true, at: t0.addingTimeInterval(3.6))
        #expect(r4.status == .inCall(processCount: 1))
        #expect(r4.callTransition == true)

        // Brief 1s dip in input should NOT end call
        let inactive = [makeLineProcess(input: false, output: false)]
        let r5 = sm.evaluate(processes: inactive, isLineAppRunning: true, at: t0.addingTimeInterval(5.0))
        #expect(r5.status == .inCall(processCount: 1))
        #expect(r5.callTransition == nil)

        let r6 = sm.evaluate(processes: active, isLineAppRunning: true, at: t0.addingTimeInterval(6.0))
        #expect(r6.status == .inCall(processCount: 1))
        #expect(r6.callTransition == nil)

        // Sustained 3.1s inactivity ends call
        _ = sm.evaluate(processes: inactive, isLineAppRunning: true, at: t0.addingTimeInterval(7.0))
        let r7 = sm.evaluate(processes: inactive, isLineAppRunning: true, at: t0.addingTimeInterval(10.1))
        #expect(r7.status == .idle)
        #expect(r7.callTransition == false)
    }
}
