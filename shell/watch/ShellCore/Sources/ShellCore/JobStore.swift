import Foundation

/// Durable local state: a JSON index of jobs plus the clips the watch still
/// owns. Every change is written atomically before any network call, so a
/// recording survives suspension, relaunch and an offline Mac.
public final class JobStore: @unchecked Sendable {
    public let directory: URL
    public let audioDirectory: URL
    private let indexURL: URL
    private let lock = NSLock()
    private var jobs: [UUID: LocalJob] = [:]
    /// Server deletes that couldn't be sent yet (offline discard).
    public private(set) var pendingDeletes: [String] = []
    public private(set) var pendingClearHistory = false

    private struct Index: Codable {
        var jobs: [LocalJob]
        var pendingDeletes: [String]
        var pendingClearHistory: Bool?
    }

    public init(directory: URL) throws {
        self.directory = directory
        self.audioDirectory = directory.appendingPathComponent("audio", isDirectory: true)
        self.indexURL = directory.appendingPathComponent("jobs.json")
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: indexURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let index = try? decoder.decode(Index.self, from: data) {
                for j in index.jobs { jobs[j.id] = j }
                pendingDeletes = index.pendingDeletes
                pendingClearHistory = index.pendingClearHistory ?? false
            }
        }
    }

    // MARK: reads

    public func job(_ id: UUID) -> LocalJob? {
        lock.lock(); defer { lock.unlock() }
        return jobs[id]
    }

    /// Most recent first; discarded jobs are hidden.
    public func inbox() -> [LocalJob] {
        lock.lock(); defer { lock.unlock() }
        return jobs.values.filter { $0.status != nil }.sorted { $0.createdAt > $1.createdAt }
    }

    public func all() -> [LocalJob] {
        lock.lock(); defer { lock.unlock() }
        return Array(jobs.values)
    }

    public func audioURL(for job: LocalJob) -> URL? {
        guard let f = job.audioFile else { return nil }
        return audioDirectory.appendingPathComponent(f)
    }

    // MARK: writes

    public func upsert(_ job: LocalJob) throws {
        lock.lock(); defer { lock.unlock() }
        jobs[job.id] = job
        try persistLocked()
    }

    @discardableResult
    public func update(_ id: UUID, now: Date = Date(), _ change: (inout LocalJob) -> Void) throws -> LocalJob? {
        lock.lock(); defer { lock.unlock() }
        guard var j = jobs[id] else { return nil }
        change(&j)
        j.updatedAt = now
        jobs[id] = j
        try persistLocked()
        return j
    }

    /// Moves a finished recording into the store and records the job, before upload.
    public func adoptRecording(at source: URL, job: LocalJob) throws -> LocalJob {
        var j = job
        let ext = source.pathExtension.isEmpty ? "m4a" : source.pathExtension
        let name = "\(job.id.uuidString).\(ext)"
        let dest = audioDirectory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.moveItem(at: source, to: dest)
        j.audioFile = name
        try upsert(j)
        return j
    }

    public func deleteAudio(_ id: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        guard var j = jobs[id], let f = j.audioFile else { return }
        try? FileManager.default.removeItem(at: audioDirectory.appendingPathComponent(f))
        j.audioFile = nil
        jobs[id] = j
        try persistLocked()
    }

    /// Immediate local removal: record and audio.
    public func remove(_ id: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        if let f = jobs[id]?.audioFile {
            try? FileManager.default.removeItem(at: audioDirectory.appendingPathComponent(f))
        }
        jobs[id] = nil
        try persistLocked()
    }

    public func queueServerDelete(_ id: String) throws {
        lock.lock(); defer { lock.unlock() }
        if !pendingDeletes.contains(id) { pendingDeletes.append(id) }
        try persistLocked()
    }

    public func clearPendingDelete(_ id: String) throws {
        lock.lock(); defer { lock.unlock() }
        pendingDeletes.removeAll { $0 == id }
        try persistLocked()
    }

    public func setPendingClearHistory(_ value: Bool) throws {
        lock.lock(); defer { lock.unlock() }
        pendingClearHistory = value
        try persistLocked()
    }

    /// Clear history: everything local goes now, audio included.
    public func removeAll() throws {
        lock.lock(); defer { lock.unlock() }
        for j in jobs.values {
            if let f = j.audioFile {
                try? FileManager.default.removeItem(at: audioDirectory.appendingPathComponent(f))
            }
        }
        jobs = [:]
        try persistLocked()
    }

    private func persistLocked() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let index = Index(
            jobs: jobs.values.sorted { $0.createdAt < $1.createdAt },
            pendingDeletes: pendingDeletes,
            pendingClearHistory: pendingClearHistory
        )
        let data = try encoder.encode(index)
        try data.write(to: indexURL, options: [.atomic])
    }
}
