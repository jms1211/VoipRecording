import Foundation

/// Pure, deterministic state machine for detecting active LINE VoIP calls with debouncing.
public struct LineCallStateMachine: Sendable {
    public let startDebounceSeconds: TimeInterval
    public let stopDebounceSeconds: TimeInterval

    public private(set) var status: LineCallStatus = .notRunning
    private var activeSince: Date?
    private var inactiveSince: Date?

    public init(startDebounceSeconds: TimeInterval = 1.5, stopDebounceSeconds: TimeInterval = 3.0) {
        self.startDebounceSeconds = startDebounceSeconds
        self.stopDebounceSeconds = stopDebounceSeconds
    }

    /// Evaluates current process state at `now` and returns the updated `LineCallStatus`
    /// plus an optional call transition event (`true` = call started, `false` = call ended).
    @discardableResult
    public mutating func evaluate(
        processes: [AudioProcessInfo],
        isLineAppRunning: Bool,
        at now: Date
    ) -> (status: LineCallStatus, callTransition: Bool?) {
        let lineProcesses = processes.filter(\.isLineProcess)

        if !isLineAppRunning && lineProcesses.isEmpty {
            let wasInCall = isInCall
            status = .notRunning
            activeSince = nil
            inactiveSince = nil
            return (status, wasInCall ? false : nil)
        }

        // During a LINE VoIP call, LINE actively runs audio input (mic) and/or audio I/O.
        let activeCallProcesses = lineProcesses.filter { $0.isRunningInput && ($0.isRunningOutput || $0.isRunning) }
        let isCallSignalActive = !activeCallProcesses.isEmpty

        if isCallSignalActive {
            inactiveSince = nil
            if isInCall {
                status = .inCall(processCount: activeCallProcesses.count)
                return (status, nil)
            }

            if let start = activeSince {
                if now.timeIntervalSince(start) >= startDebounceSeconds {
                    status = .inCall(processCount: activeCallProcesses.count)
                    return (status, true)
                }
            } else {
                activeSince = now
            }
            status = .idle
            return (status, nil)
        } else {
            activeSince = nil
            if isInCall {
                if let stopStart = inactiveSince {
                    if now.timeIntervalSince(stopStart) >= stopDebounceSeconds {
                        status = .idle
                        inactiveSince = nil
                        return (status, false)
                    }
                } else {
                    inactiveSince = now
                }
                return (status, nil)
            } else {
                status = .idle
                return (status, nil)
            }
        }
    }

    private var isInCall: Bool {
        if case .inCall = status { return true }
        return false
    }
}

/// Periodic monitor polling Core Audio process states for LINE VoIP calls.
@MainActor
public final class LineCallMonitor {
    private let discovery: AudioProcessDiscovering
    private var stateMachine: LineCallStateMachine
    private var task: Task<Void, Never>?

    public var onStatusChange: ((LineCallStatus, Bool?) -> Void)?

    public init(
        discovery: AudioProcessDiscovering = CoreAudioProcessDiscovery(),
        startDebounceSeconds: TimeInterval = 1.5,
        stopDebounceSeconds: TimeInterval = 3.0
    ) {
        self.discovery = discovery
        self.stateMachine = LineCallStateMachine(
            startDebounceSeconds: startDebounceSeconds,
            stopDebounceSeconds: stopDebounceSeconds
        )
    }

    public func start(pollIntervalSeconds: TimeInterval = 0.5) {
        stop()
        let intervalNanos = UInt64(max(0.1, pollIntervalSeconds) * 1_000_000_000)
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let processes = self.discovery.listAudioProcesses()
                let isRunning = self.discovery.isLineAppRunning()
                let result = self.stateMachine.evaluate(
                    processes: processes,
                    isLineAppRunning: isRunning,
                    at: Date()
                )
                self.onStatusChange?(result.status, result.callTransition)
                try? await Task.sleep(nanoseconds: intervalNanos)
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }
}
