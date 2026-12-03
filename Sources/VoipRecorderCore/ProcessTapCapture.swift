import CoreAudio
import Foundation

/// Captures remote process audio (e.g. LINE VoIP output) using macOS 14.2+ Core Audio Process Taps
/// and pushes unified 48 kHz mono Float32 samples into a lock-free `AudioRingBuffer`.
public final class ProcessTapCapture: @unchecked Sendable {
    public static let targetSampleRate: Double = 48_000

    private var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateDeviceID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var isRunning = false

    private let ioQueue = DispatchQueue(label: "com.voiprecording.processtap.io", qos: .userInitiated)
    private let processDiscovery: AudioProcessDiscovering

    public init(processDiscovery: AudioProcessDiscovering = CoreAudioProcessDiscovery()) {
        self.processDiscovery = processDiscovery
    }

    deinit {
        stop()
    }

    public func start(target: RecordingTarget, into ringBuffer: AudioRingBuffer) throws {
        stop()

        guard #available(macOS 14.2, *) else {
            throw RecorderError.unsupportedOS
        }

        do {
            let tapDescription = try makeTapDescription(for: target)
            tapDescription.name = "LineVoIPRecorder Tap"
            tapDescription.uuid = UUID()
            tapDescription.muteBehavior = .unmuted
            tapDescription.isPrivate = true

            var createdTapID = AudioObjectID(kAudioObjectUnknown)
            let tapStatus = AudioHardwareCreateProcessTap(tapDescription, &createdTapID)
            guard tapStatus == noErr, createdTapID != AudioObjectID(kAudioObjectUnknown) else {
                throw RecorderError.coreAudioError(operation: "AudioHardwareCreateProcessTap", status: tapStatus)
            }
            self.tapID = createdTapID

            let tapFormat = try CoreAudioHelpers.getPropertyValue(
                objectID: createdTapID,
                selector: kAudioTapPropertyFormat,
                initialValue: AudioStreamBasicDescription()
            )

            guard tapFormat.mSampleRate > 0, tapFormat.mChannelsPerFrame > 0 else {
                throw RecorderError.invalidTapFormat
            }

            let isInterleaved = (tapFormat.mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0
            let resampler = LinearPCMDownmixerResampler(
                sourceSampleRate: tapFormat.mSampleRate,
                targetSampleRate: Self.targetSampleRate,
                channelCount: Int(tapFormat.mChannelsPerFrame),
                isInterleaved: isInterleaved
            )

            let aggUID = "com.voiprecording.tap.\(UUID().uuidString)"
            var subTapDict: [String: Any] = [
                kAudioSubTapUIDKey: tapDescription.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true
            ]
            subTapDict[kAudioSubTapDriftCompensationQualityKey] = 127

            var aggDict: [String: Any] = [
                kAudioAggregateDeviceNameKey: "LineVoIPRecorder Aggregate",
                kAudioAggregateDeviceUIDKey: aggUID,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [subTapDict]
            ]

            if let outputSummary = CoreAudioProcessDiscovery.defaultOutputDeviceSummary() {
                aggDict[kAudioAggregateDeviceMainSubDeviceKey] = outputSummary.uid
                aggDict[kAudioAggregateDeviceSubDeviceListKey] = [
                    [kAudioSubDeviceUIDKey: outputSummary.uid]
                ]
            }

            var createdAggID = AudioObjectID(kAudioObjectUnknown)
            let aggStatus = AudioHardwareCreateAggregateDevice(aggDict as CFDictionary, &createdAggID)
            guard aggStatus == noErr, createdAggID != AudioObjectID(kAudioObjectUnknown) else {
                throw RecorderError.coreAudioError(operation: "AudioHardwareCreateAggregateDevice", status: aggStatus)
            }
            self.aggregateDeviceID = createdAggID

            var createdIOProcID: AudioDeviceIOProcID?
            let ioStatus = AudioDeviceCreateIOProcIDWithBlock(
                &createdIOProcID,
                createdAggID,
                ioQueue
            ) { _, inInputData, _, _, _ in
                resampler.process(audioBufferList: inInputData, into: ringBuffer)
            }

            guard ioStatus == noErr, let createdIOProcID else {
                throw RecorderError.coreAudioError(operation: "AudioDeviceCreateIOProcIDWithBlock", status: ioStatus)
            }
            self.ioProcID = createdIOProcID

            let startStatus = AudioDeviceStart(createdAggID, createdIOProcID)
            guard startStatus == noErr else {
                throw RecorderError.coreAudioError(operation: "AudioDeviceStart", status: startStatus)
            }

            self.isRunning = true
        } catch {
            stop()
            throw error
        }
    }

    public func stop() {
        if isRunning,
           aggregateDeviceID != AudioObjectID(kAudioObjectUnknown),
           let ioProcID {
            AudioDeviceStop(aggregateDeviceID, ioProcID)
        }
        isRunning = false

        if aggregateDeviceID != AudioObjectID(kAudioObjectUnknown), let ioProcID {
            AudioDeviceDestroyIOProcID(aggregateDeviceID, ioProcID)
        }
        ioProcID = nil

        if aggregateDeviceID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
        }

        if tapID != AudioObjectID(kAudioObjectUnknown) {
            if #available(macOS 14.2, *) {
                AudioHardwareDestroyProcessTap(tapID)
            }
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    @available(macOS 14.2, *)
    private func makeTapDescription(for target: RecordingTarget) throws -> CATapDescription {
        switch target {
        case .line:
            let lineObjects = processDiscovery.listAudioProcesses()
                .filter(\.isLineProcess)
                .map(\.id)

            if !lineObjects.isEmpty {
                return CATapDescription(stereoMixdownOfProcesses: lineObjects)
            }

            if #available(macOS 26.0, *) {
                let desc = CATapDescription()
                desc.bundleIDs = [
                    "jp.naver.line.mac",
                    "jp.naver.line.mac.LineCall",
                    "LINE.AudioService",
                    "LINE.MediaService"
                ]
                desc.isMixdown = true
                desc.isMono = false
                desc.isProcessRestoreEnabled = true
                return desc
            } else {
                throw RecorderError.targetProcessNotActive(
                    "LINE 目前尚未啟動音訊串流，請先撥通或開始播放音訊後再錄音，或切換為「全部系統音訊」。"
                )
            }

        case .process(let info):
            return CATapDescription(stereoMixdownOfProcesses: [info.id])

        case .systemAudio:
            var excluded: [AudioObjectID] = []
            if let selfObject = CoreAudioHelpers.translatePIDToProcessObject(
                pid: ProcessInfo.processInfo.processIdentifier
            ) {
                excluded.append(selfObject)
            }
            return CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
        }
    }
}
