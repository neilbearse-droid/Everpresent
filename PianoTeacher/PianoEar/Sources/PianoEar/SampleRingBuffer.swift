import Synchronization

/// Lock-free single-producer, single-consumer ring of audio samples.
///
/// The audio thread calls `write` (never blocks, never allocates); the
/// analysis queue calls `read`. If the reader falls behind by more than the
/// capacity, the oldest samples are dropped by the writer refusing new ones,
/// and `droppedSamples` counts them.
public final class SampleRingBuffer: @unchecked Sendable {
    // Safety: storage is only written by the single producer in the region
    // it owns (between read and write index), and only read by the single
    // consumer in the region it owns. Indices are atomics with
    // acquire/release ordering, which publishes the sample data.
    private let storage: UnsafeMutablePointer<Float>
    private let capacity: Int
    private let writeIndex = Atomic<Int>(0)   // total samples ever written
    private let readIndex = Atomic<Int>(0)    // total samples ever read
    private let dropped = Atomic<Int>(0)

    public init(capacity: Int) {
        self.capacity = capacity
        storage = .allocate(capacity: capacity)
        storage.initialize(repeating: 0, count: capacity)
    }

    deinit { storage.deallocate() }

    public var droppedSamples: Int { dropped.load(ordering: .relaxed) }

    /// Producer side. Real-time safe.
    public func write(_ samples: UnsafePointer<Float>, count: Int) {
        let w = writeIndex.load(ordering: .relaxed)
        let r = readIndex.load(ordering: .acquiring)
        let free = capacity - (w - r)
        let n = min(count, free)
        if n < count { dropped.wrappingAdd(count - n, ordering: .relaxed) }
        for i in 0..<n { storage[(w + i) % capacity] = samples[i] }
        writeIndex.store(w + n, ordering: .releasing)
    }

    /// Consumer side. Copies up to `maxCount` samples into `out`, returns how many.
    public func read(into out: UnsafeMutablePointer<Float>, maxCount: Int) -> Int {
        let r = readIndex.load(ordering: .relaxed)
        let w = writeIndex.load(ordering: .acquiring)
        let n = min(maxCount, w - r)
        for i in 0..<n { out[i] = storage[(r + i) % capacity] }
        readIndex.store(r + n, ordering: .releasing)
        return n
    }

    /// Samples waiting to be read.
    public var available: Int {
        writeIndex.load(ordering: .acquiring) - readIndex.load(ordering: .relaxed)
    }
}
