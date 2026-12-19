import Foundation
import os

/// Hands stereo samples from the audio I/O queue to the analysis queue.
/// The lock is held only for a memcpy, so the I/O side never waits long.
final class StereoFIFO {
    private let capacity: Int
    private var left: [Float]
    private var right: [Float]
    private var writeIndex = 0
    private var count = 0
    private let lock = OSAllocatedUnfairLock()

    init(capacity: Int = 1 << 17) {
        self.capacity = capacity
        left = [Float](repeating: 0, count: capacity)
        right = [Float](repeating: 0, count: capacity)
    }

    func write(_ l: UnsafeBufferPointer<Float>, _ r: UnsafeBufferPointer<Float>) {
        let n = min(l.count, r.count, capacity)
        guard n > 0 else { return }
        lock.lock()
        for i in 0..<n {
            left[writeIndex] = l[i]
            right[writeIndex] = r[i]
            writeIndex += 1
            if writeIndex == capacity { writeIndex = 0 }
        }
        count = min(count + n, capacity) // overflow drops the oldest samples
        lock.unlock()
    }

    /// Moves every pending sample into the given arrays (replacing their contents).
    func drain(into l: inout [Float], _ r: inout [Float]) {
        lock.lock()
        let n = count
        var readIndex = writeIndex - n
        if readIndex < 0 { readIndex += capacity }
        l.removeAll(keepingCapacity: true)
        r.removeAll(keepingCapacity: true)
        l.reserveCapacity(n)
        r.reserveCapacity(n)
        for _ in 0..<n {
            l.append(left[readIndex])
            r.append(right[readIndex])
            readIndex += 1
            if readIndex == capacity { readIndex = 0 }
        }
        count = 0
        lock.unlock()
    }

    func reset() {
        lock.lock()
        count = 0
        writeIndex = 0
        lock.unlock()
    }
}
