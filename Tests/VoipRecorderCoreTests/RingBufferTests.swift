import Testing
@testable import VoipRecorderCore

@Suite("RingBufferTests")
struct RingBufferTests {
    @Test func writeReadWrapAroundAndDropOldest() {
        let rb = AudioRingBuffer(capacity: 8)
        #expect(rb.availableToRead == 0)
        #expect(rb.availableToWrite == 8)

        let firstWrite = rb.write([1, 2, 3, 4, 5])
        #expect(firstWrite == 5)
        #expect(rb.availableToRead == 5)

        let firstRead = rb.read(count: 3)
        #expect(firstRead == [1, 2, 3])
        #expect(rb.availableToRead == 2)

        // Wrap around capacity boundary
        let secondWrite = rb.write([6, 7, 8, 9, 10, 11])
        #expect(secondWrite == 6)
        #expect(rb.availableToRead == 8)

        // Overflow write should write 0
        #expect(rb.write([99]) == 0)

        let dropped = rb.dropOldest(3)
        #expect(dropped == 3)
        #expect(rb.availableToRead == 5)

        let rest = rb.read(count: 10)
        #expect(rest == [7, 8, 9, 10, 11])
        #expect(rb.availableToRead == 0)
    }

    @Test func concurrentSingleProducerSingleConsumer() async {
        let rb = AudioRingBuffer(capacity: 4096)
        let totalSamples = 50_000

        let producer = Task.detached {
            var next = 0
            var chunk = [Float](repeating: 0, count: 128)
            while next < totalSamples {
                let count = min(chunk.count, totalSamples - next)
                for i in 0..<count {
                    chunk[i] = Float(next + i)
                }
                let written = chunk.withUnsafeBufferPointer { buf in
                    rb.write(UnsafeBufferPointer(start: buf.baseAddress, count: count))
                }
                next += written
                if written == 0 {
                    await Task.yield()
                }
            }
        }

        let consumer = Task.detached { () -> [Float] in
            var received: [Float] = []
            received.reserveCapacity(totalSamples)
            while received.count < totalSamples {
                let read = rb.read(count: 256)
                if read.isEmpty {
                    await Task.yield()
                } else {
                    received.append(contentsOf: read)
                }
            }
            return received
        }

        await producer.value
        let result = await consumer.value
        #expect(result.count == totalSamples)
        for i in 0..<totalSamples {
            if result[i] != Float(i) {
                Issue.record("Mismatch at index \(i): expected \(i), got \(result[i])")
                break
            }
        }
    }
}
