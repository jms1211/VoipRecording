import CoreAudio
import Foundation

/// Low-level Core Audio property access helpers.
enum CoreAudioHelpers {
    static func systemObjectID() -> AudioObjectID {
        AudioObjectID(kAudioObjectSystemObject)
    }

    static func getPropertyDataSize(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
        qualifierDataSize: UInt32 = 0,
        qualifierData: UnsafeRawPointer? = nil
    ) throws -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: element
        )
        var size: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(
            objectID,
            &address,
            qualifierDataSize,
            qualifierData,
            &size
        )
        guard status == noErr else {
            throw RecorderError.coreAudioError(operation: "GetPropertyDataSize(\(selector))", status: status)
        }
        return size
    }

    static func getPropertyValue<T>(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
        initialValue: T,
        qualifierDataSize: UInt32 = 0,
        qualifierData: UnsafeRawPointer? = nil
    ) throws -> T {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: element
        )
        var value = initialValue
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(
                objectID,
                &address,
                qualifierDataSize,
                qualifierData,
                &size,
                ptr
            )
        }
        guard status == noErr else {
            throw RecorderError.coreAudioError(operation: "GetPropertyData(\(selector))", status: status)
        }
        return value
    }

    static func getPropertyArray<T>(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) throws -> [T] {
        var size = try getPropertyDataSize(objectID: objectID, selector: selector, scope: scope, element: element)
        guard size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<T>.stride
        guard count > 0 else { return [] }
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: element
        )
        let buffer = UnsafeMutablePointer<T>.allocate(capacity: count)
        defer { buffer.deallocate() }
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, buffer)
        guard status == noErr else {
            throw RecorderError.coreAudioError(operation: "GetPropertyArray(\(selector))", status: status)
        }
        let actualCount = Int(size) / MemoryLayout<T>.stride
        return Array(UnsafeBufferPointer(start: buffer, count: actualCount))
    }

    static func getCFStringProperty(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) throws -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: element
        )
        var cfString: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &cfString) { ptr in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, ptr)
        }
        guard status == noErr else {
            throw RecorderError.coreAudioError(operation: "GetCFString(\(selector))", status: status)
        }
        return cfString?.takeRetainedValue() as String?
    }

    static func translatePIDToProcessObject(pid: pid_t) -> AudioObjectID? {
        var pidValue = pid
        let result = try? withUnsafePointer(to: &pidValue) { pidPtr in
            try getPropertyValue(
                objectID: systemObjectID(),
                selector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                initialValue: AudioObjectID(kAudioObjectUnknown),
                qualifierDataSize: UInt32(MemoryLayout<pid_t>.size),
                qualifierData: pidPtr
            )
        }
        guard let result, result != AudioObjectID(kAudioObjectUnknown) else {
            return nil
        }
        return result
    }

    static func defaultOutputDeviceID() -> AudioObjectID? {
        let id = try? getPropertyValue(
            objectID: systemObjectID(),
            selector: kAudioHardwarePropertyDefaultOutputDevice,
            initialValue: AudioObjectID(kAudioObjectUnknown)
        )
        guard let id, id != AudioObjectID(kAudioObjectUnknown) else { return nil }
        return id
    }

    static func defaultInputDeviceID() -> AudioObjectID? {
        let id = try? getPropertyValue(
            objectID: systemObjectID(),
            selector: kAudioHardwarePropertyDefaultInputDevice,
            initialValue: AudioObjectID(kAudioObjectUnknown)
        )
        guard let id, id != AudioObjectID(kAudioObjectUnknown) else { return nil }
        return id
    }

    static func deviceUID(for deviceID: AudioObjectID) -> String? {
        try? getCFStringProperty(objectID: deviceID, selector: kAudioDevicePropertyDeviceUID)
    }

    static func deviceName(for deviceID: AudioObjectID) -> String? {
        try? getCFStringProperty(objectID: deviceID, selector: kAudioObjectPropertyName)
    }
}
