import AppKit
import CoreAudio
import Foundation

/// Abstraction over Core Audio process discovery so call detection and UI are testable.
public protocol AudioProcessDiscovering: Sendable {
    func listAudioProcesses() -> [AudioProcessInfo]
    func isLineAppRunning() -> Bool
}

public struct AudioDeviceSummary: Sendable {
    public let id: AudioObjectID
    public let name: String
    public let uid: String

    public init(id: AudioObjectID, name: String, uid: String) {
        self.id = id
        self.name = name
        self.uid = uid
    }
}

/// Concrete Core Audio implementation for discovering active audio processes and devices.
public struct CoreAudioProcessDiscovery: AudioProcessDiscovering {
    public init() {}

    public func listAudioProcesses() -> [AudioProcessInfo] {
        guard let objectIDs: [AudioObjectID] = try? CoreAudioHelpers.getPropertyArray(
            objectID: CoreAudioHelpers.systemObjectID(),
            selector: kAudioHardwarePropertyProcessObjectList
        ) else {
            return []
        }

        let myPID = ProcessInfo.processInfo.processIdentifier
        var results: [AudioProcessInfo] = []
        results.reserveCapacity(objectIDs.count)

        for objectID in objectIDs {
            guard let pid = try? CoreAudioHelpers.getPropertyValue(
                objectID: objectID,
                selector: kAudioProcessPropertyPID,
                initialValue: pid_t(0)
            ), pid > 0, pid != myPID else {
                continue
            }

            let bundleID = (try? CoreAudioHelpers.getCFStringProperty(
                objectID: objectID,
                selector: kAudioProcessPropertyBundleID
            )) ?? ""

            let isRunningVal = (try? CoreAudioHelpers.getPropertyValue(
                objectID: objectID,
                selector: kAudioProcessPropertyIsRunning,
                initialValue: UInt32(0)
            )) ?? 0

            let isRunningInputVal = (try? CoreAudioHelpers.getPropertyValue(
                objectID: objectID,
                selector: kAudioProcessPropertyIsRunningInput,
                initialValue: UInt32(0)
            )) ?? 0

            let isRunningOutputVal = (try? CoreAudioHelpers.getPropertyValue(
                objectID: objectID,
                selector: kAudioProcessPropertyIsRunningOutput,
                initialValue: UInt32(0)
            )) ?? 0

            let appName = Self.resolveProcessName(pid: pid, bundleID: bundleID)

            results.append(AudioProcessInfo(
                id: objectID,
                pid: pid,
                bundleID: bundleID,
                name: appName,
                isRunning: isRunningVal != 0,
                isRunningInput: isRunningInputVal != 0,
                isRunningOutput: isRunningOutputVal != 0
            ))
        }

        return results.sorted { lhs, rhs in
            if lhs.isLineProcess != rhs.isLineProcess {
                return lhs.isLineProcess
            }
            if lhs.isRunning != rhs.isRunning {
                return lhs.isRunning
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    public func isLineAppRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "jp.naver.line.mac").isEmpty
    }

    public static func defaultOutputDeviceSummary() -> AudioDeviceSummary? {
        guard let id = CoreAudioHelpers.defaultOutputDeviceID(),
              let uid = CoreAudioHelpers.deviceUID(for: id) else {
            return nil
        }
        let name = CoreAudioHelpers.deviceName(for: id) ?? "Default Output"
        return AudioDeviceSummary(id: id, name: name, uid: uid)
    }

    public static func defaultInputDeviceSummary() -> AudioDeviceSummary? {
        guard let id = CoreAudioHelpers.defaultInputDeviceID(),
              let uid = CoreAudioHelpers.deviceUID(for: id) else {
            return nil
        }
        let name = CoreAudioHelpers.deviceName(for: id) ?? "Default Input"
        return AudioDeviceSummary(id: id, name: name, uid: uid)
    }

    private static func resolveProcessName(pid: pid_t, bundleID: String) -> String {
        if let app = NSRunningApplication(processIdentifier: pid),
           let localizedName = app.localizedName, !localizedName.isEmpty {
            return localizedName
        }
        if !bundleID.isEmpty {
            return bundleID.components(separatedBy: ".").last ?? bundleID
        }
        return "PID \(pid)"
    }
}
