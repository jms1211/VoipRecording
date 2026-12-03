import CAudioRingBuffer
import Foundation

/// Swift wrapper around the lock-free C SPSC float ring buffer.
/// Safe to share between a single real-time audio producer thread and a single consumer thread.
public final class AudioRingBuffer: @unchecked Sendable {
    private let handle: OpaquePointer

    public let capacity: Int

    public init(capacity: Int) {
        precondition(capacity > 0, "Ring buffer capacity must be positive")
        guard let ptr = CARingBufferCreate(capacity) else {
            fatalError("Failed to allocate CARingBuffer of capacity \(capacity)")
        }
        self.handle = ptr
        self.capacity = capacity
    }

    deinit {
        CARingBufferDestroy(handle)
    }

    public var availableToRead: Int {
        Int(CARingBufferAvailableToRead(handle))
    }

    public var availableToWrite: Int {
        Int(CARingBufferAvailableToWrite(handle))
    }

    @discardableResult
    public func write(_ samples: UnsafeBufferPointer<Float>) -> Int {
        guard let base = samples.baseAddress, !samples.isEmpty else { return 0 }
        return Int(CARingBufferWrite(handle, base, samples.count))
    }

    @discardableResult
    public func write(_ samples: [Float]) -> Int {
        samples.withUnsafeBufferPointer { write($0) }
    }

    @discardableResult
    public func read(into destination: UnsafeMutableBufferPointer<Float>) -> Int {
        guard let base = destination.baseAddress, !destination.isEmpty else { return 0 }
        return Int(CARingBufferRead(handle, base, destination.count))
    }

    public func read(count: Int) -> [Float] {
        guard count > 0 else { return [] }
        var output = [Float](repeating: 0, count: count)
        let readCount = output.withUnsafeMutableBufferPointer { buffer in
            read(into: buffer)
        }
        if readCount < count {
            output.removeLast(count - readCount)
        }
        return output
    }

    @discardableResult
    public func dropOldest(_ count: Int) -> Int {
        guard count > 0 else { return 0 }
        return Int(CARingBufferDropOldest(handle, count))
    }

    public func reset() {
        CARingBufferReset(handle)
    }
}
