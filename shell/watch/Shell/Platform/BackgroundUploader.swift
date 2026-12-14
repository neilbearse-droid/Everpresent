import Foundation
import ShellCore
import WatchKit

/// File-backed background uploads for clips that are still unsent when the
/// app leaves the foreground. Completion can arrive late, twice, or after a
/// relaunch; every result goes through JobCoordinator.uploadFinished, which is
/// idempotent, and the Mac deduplicates by job ID.
final class BackgroundUploader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let identifier = "shell.background-upload"

    private var session: URLSession!
    private var bodies: [Int: Data] = [:]
    private let lock = NSLock()
    private var pendingRefreshTasks: [WKURLSessionRefreshBackgroundTask] = []
    var onFinished: ((UUID, Int, Data) -> Void)?

    override init() {
        super.init()
        let config = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func enqueue(_ job: LocalJob, file: URL, request: URLRequest) {
        session.getAllTasks { tasks in
            // One transfer per job: don't stack duplicates.
            if tasks.contains(where: { $0.taskDescription == job.id.uuidString }) { return }
            let task = self.session.uploadTask(with: request, fromFile: file)
            task.taskDescription = job.id.uuidString
            task.resume()
        }
    }

    func handle(_ task: WKURLSessionRefreshBackgroundTask) {
        lock.lock()
        pendingRefreshTasks.append(task)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock(); defer { lock.unlock() }
        bodies[dataTask.taskIdentifier, default: Data()].append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let body = bodies.removeValue(forKey: task.taskIdentifier) ?? Data()
        lock.unlock()
        guard let desc = task.taskDescription, let id = UUID(uuidString: desc) else { return }
        let status = error == nil ? ((task.response as? HTTPURLResponse)?.statusCode ?? 0) : 0
        onFinished?(id, status, body)
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        lock.lock()
        let tasks = pendingRefreshTasks
        pendingRefreshTasks = []
        lock.unlock()
        DispatchQueue.main.async {
            for t in tasks { t.setTaskCompletedWithSnapshot(false) }
        }
    }
}
