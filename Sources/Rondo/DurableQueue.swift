import AppKit
import SwiftUI
import Darwin

// The filename isn't a version. lstat deliberately rejects links and directories.
struct QueueFileVersion: Codable, Equatable, Hashable {
    let device: Int64, inode: UInt64, size: Int64
    let modifiedSeconds: Int64, modifiedNanos: Int64
    let changedSeconds: Int64, changedNanos: Int64
    static func read(_ path: String) -> Self? {
        var s = stat()
        guard path.withCString({ lstat($0, &s) }) == 0, s.st_mode & S_IFMT == S_IFREG else { return nil }
        return Self(device: Int64(s.st_dev), inode: UInt64(s.st_ino), size: s.st_size,
                    modifiedSeconds: Int64(s.st_mtimespec.tv_sec), modifiedNanos: Int64(s.st_mtimespec.tv_nsec),
                    changedSeconds: Int64(s.st_ctimespec.tv_sec), changedNanos: Int64(s.st_ctimespec.tv_nsec))
    }
    // Exclusive rename can change ctime, but not the other identity fields.
    func samePublishedFile(_ other: Self?) -> Bool {
        guard let other else { return false }
        return device == other.device && inode == other.inode && size == other.size &&
            modifiedSeconds == other.modifiedSeconds && modifiedNanos == other.modifiedNanos
    }
}
enum QueuePhase: String, Codable {
    case waiting, running, retrying, publishing, succeeded, skipped, failed, cancelled
    var terminal: Bool { [.succeeded, .skipped, .failed, .cancelled].contains(self) }
    var title: String {
        switch self {
        case .waiting: return L("В очереди", "Queued")
        case .running: return L("В работе", "Running")
        case .retrying: return L("Ожидает повтора", "Retry scheduled")
        case .publishing: return L("Сохранение", "Publishing")
        case .succeeded: return L("Готово", "Done")
        case .skipped: return L("Пропущено", "Skipped")
        case .failed: return L("Ошибка", "Failed")
        case .cancelled: return L("Отменено", "Cancelled")
        }
    }
}
struct QueuePublishPlan: Codable {
    let stagedPath: String, version: QueueFileVersion
    var destinationPath: String
    var stageDevice: Int64? = nil
    var stageInode: UInt64? = nil
}
struct QueueJob: Codable, Identifiable {
    let id: UUID
    let batch: UUID
    let sourcePath: String
    let sourceVersion: QueueFileVersion
    let operationID: String
    let title: String
    let outputDirectory: String
    let watchKey: String?
    var configuration: String
    var phase: QueuePhase = .waiting
    var attempts: Int = 0
    var notBefore: Date? = nil
    var note: String? = nil
    var plan: QueuePublishPlan? = nil
    var publishAttempts: Int? = nil
    var cancelRequested = false
    var outputPath: String? = nil
    var outputVersion: QueueFileVersion? = nil
    var created: Date = Date()
    var url: URL { URL(fileURLWithPath: sourcePath) }
}
struct QueueJournal: Codable {
    var schema = 1
    var jobs: [QueueJob] = []
    var watchBaselines: [String: [String: QueueFileVersion]] = [:]
    var ignoredOutputs: [String: QueueFileVersion] = [:]
}
enum QueueFailure: LocalizedError {
    case message(String)
    case temporary(String)
    var errorDescription: String? {
        switch self { case .message(let s), .temporary(let s): return s }
    }
    var temporary: Bool { if case .temporary = self { return true }; return false }
}
private func queuePOSIX(_ operation: String) -> NSError {
    let code = errno
    return NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                   userInfo: [NSLocalizedDescriptionKey: "\(operation): \(String(cString: strerror(code)))"])
}

// Serialize mutations separately from conversion execution, so new submissions
// are written immediately even while another job is doing long-running work.
final class QueueLedger {
    let directory: URL
    private let file: URL
    private let mutex = NSRecursiveLock()
    private var state: QueueJournal
    private let fd: Int32
    private var persistenceError: String?
    static let maxAttempts = 3

    init(directory: URL) throws {
        self.directory = directory
        file = directory.appendingPathComponent("journal-v1.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let lock = directory.appendingPathComponent("queue.lock")
        let descriptor = lock.path.withCString { open($0, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600) }
        guard descriptor >= 0 else { throw queuePOSIX("queue lock") }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor); throw QueueFailure.message("Another Rondo process owns this queue")
        }
        do {
            if FileManager.default.fileExists(atPath: file.path) {
                state = try JSONDecoder().decode(QueueJournal.self, from: Data(contentsOf: file))
                guard state.schema == 1 else { throw QueueFailure.message("Unsupported queue journal version") }
            } else { state = QueueJournal() }
            fd = descriptor
        } catch { close(descriptor); throw error }
    }
    deinit { flock(fd, LOCK_UN); close(fd) }
    func snapshot() -> QueueJournal { mutex.withLock { state } }

    // Do not expose a transition before the write succeeds. Stop on journal errors.
    @discardableResult
    func change<T>(_ edit: (inout QueueJournal) throws -> T) throws -> T {
        try mutex.withLock {
            if let persistenceError { throw QueueFailure.message(persistenceError) }
            var next = state
            let result = try edit(&next)
            do {
                let bytes = try JSONEncoder().encode(next)
                try bytes.write(to: file, options: [.atomic])
                let handle = try FileHandle(forWritingTo: file)
                try handle.synchronize()
                try handle.close()
                state = next
            } catch {
                persistenceError = "Queue journal write stopped: \(error.localizedDescription)"
                throw error
            }
            return result
        }
    }
    func setBaseline(_ key: String, files: [String: QueueFileVersion]) throws {
        try change { s in if s.watchBaselines[key] == nil { s.watchBaselines[key] = files } }
    }
    @discardableResult
    func enqueue(_ list: [QueueJob]) throws -> [QueueJob] {
        try change { s in
            var accepted: [QueueJob] = []
            for item in list {
                if let key = item.watchKey,
                   s.jobs.contains(where: { $0.watchKey == key && $0.sourcePath == item.sourcePath &&
                                             $0.sourceVersion == item.sourceVersion }) { continue }
                s.jobs.append(item); accepted.append(item)
            }
            return accepted
        }
    }
    func recover() throws {
        try change { s in
            for i in s.jobs.indices where s.jobs[i].phase == .running {
                if s.jobs[i].cancelRequested { s.jobs[i].phase = .cancelled }
                else if s.jobs[i].attempts >= Self.maxAttempts {
                    s.jobs[i].phase = .failed; s.jobs[i].note = "Interrupted too many times; retry manually"
                } else {
                    s.jobs[i].phase = .waiting
                    s.jobs[i].note = "Interrupted; source will be checked before processing"
                }
            }
            // Publishing jobs retain their recorded manifest. Never rerun their engine.
        }
    }
    func next(now: Date) throws -> QueueJob? {
        try change { s in
            if let publishing = s.jobs.first(where: { $0.phase == .publishing && ($0.notBefore ?? .distantPast) <= now }) {
                return publishing
            }
            guard let i = s.jobs.firstIndex(where: { ($0.phase == .waiting || $0.phase == .retrying) &&
                                                     ($0.notBefore ?? .distantPast) <= now }) else { return nil }
            s.jobs[i].phase = .running
            s.jobs[i].attempts += 1
            s.jobs[i].notBefore = nil
            return s.jobs[i]
        }
    }
    func update(_ id: UUID, _ edit: (inout QueueJob) throws -> Void) throws {
        try change { s in
            guard let i = s.jobs.firstIndex(where: { $0.id == id }) else { throw QueueFailure.message("Job not found") }
            try edit(&s.jobs[i])
        }
    }
    func job(_ id: UUID) -> QueueJob? { snapshot().jobs.first { $0.id == id } }
    func wasProduced(_ path: String, version: QueueFileVersion) -> Bool {
        let s = snapshot()
        if s.ignoredOutputs[path]?.samePublishedFile(version) == true { return true }
        return s.jobs.contains { job in
            (job.outputPath == path && job.outputVersion?.samePublishedFile(version) == true) ||
            (job.plan?.destinationPath == path && job.plan?.version.samePublishedFile(version) == true)
        }
    }
    func noteExternalOutput(_ paths: [URL]) throws {
        let entries = paths.compactMap { p -> (String, QueueFileVersion)? in
            let path = p.standardizedFileURL.path
            return QueueFileVersion.read(path).map { (path, $0) }
        }
        guard !entries.isEmpty else { return }
        // A durable success is already recorded; avoid rewriting the entire
        // journal from its own completion notification.
        let pending = entries.filter { !wasProduced($0.0, version: $0.1) }
        guard !pending.isEmpty else { return }
        try change { s in for (path, version) in pending { s.ignoredOutputs[path] = version } }
    }
    func retry(_ id: UUID, configuration: String) throws {
        try update(id) { job in
            guard [.failed, .cancelled, .skipped].contains(job.phase) else { throw QueueFailure.message("Job isn't stopped") }
            if job.plan == nil && QueueFileVersion.read(job.sourcePath) != job.sourceVersion {
                throw QueueFailure.message("Source changed or is missing; select the new file again")
            }
            job.configuration = configuration
            job.attempts = 0; job.publishAttempts = nil; job.notBefore = nil; job.note = nil; job.cancelRequested = false
            job.phase = job.plan == nil ? .waiting : .publishing
        }
    }
    func cancelOutstanding() throws {
        try change { s in
            for i in s.jobs.indices {
                if [.waiting, .retrying].contains(s.jobs[i].phase) { s.jobs[i].phase = .cancelled }
                else if s.jobs[i].phase == .running { s.jobs[i].cancelRequested = true }
            }
        }
    }
}

// File output is staged on the destination volume. The durable manifest is written
// BEFORE publishing; an exclusive rename ensures an existing path is never replaced.
final class QueueExecutor {
    let ledger: QueueLedger
    var operation: (QueueJob, URL) throws -> [URL]
    var configuration: () -> String
    var onClaim: (() -> Void)?
    var afterPlan: (() throws -> Void)? // failure injection in queue self-test
    var afterRename: (() throws -> Void)?
    var now: () -> Date = Date.init
    init(ledger: QueueLedger, configuration: @escaping () -> String,
         operation: @escaping (QueueJob, URL) throws -> [URL]) {
        self.ledger = ledger; self.configuration = configuration; self.operation = operation
    }
    func runOne() throws -> QueueJob? {
        let s = ledger.snapshot()
        guard s.jobs.contains(where: { [.waiting, .retrying, .publishing].contains($0.phase) &&
                                        ($0.notBefore ?? .distantPast) <= now() }) else { return nil }
        guard let job = try ledger.next(now: now()) else { return nil }
        onClaim?()
        if job.phase == .publishing {
            try completePublish(job); return ledger.job(job.id)
        }
        let fm = FileManager.default
        var stage: URL?
        var stageIdentity: (dev_t, ino_t)?
        func cleanupStage() {
            guard let stage, let identity = stageIdentity else { return }
            var st = stat()
            guard stage.path.withCString({ lstat($0, &st) }) == 0, st.st_mode & S_IFMT == S_IFDIR,
                  st.st_dev == identity.0, st.st_ino == identity.1 else { return }
            try? fm.removeItem(at: stage)
        }
        var planPersisted = false
        do {
            guard QueueFileVersion.read(job.sourcePath) == job.sourceVersion else {
                throw QueueFailure.message("Source changed or is missing; select the new file again")
            }
            guard configuration() == job.configuration else {
                throw QueueFailure.message("Conversion settings changed; review and retry manually")
            }
            guard ledger.job(job.id)?.cancelRequested != true else { throw RondoCancelled() }
            let dest = URL(fileURLWithPath: job.outputDirectory, isDirectory: true).resolvingSymlinksInPath()
            try fm.createDirectory(at: dest, withIntermediateDirectories: true)
            // A new attempt gets its own directory; an orphaned child process may
            // still be writing to a previous attempt after an unexpected exit.
            let staging = dest.appendingPathComponent(".rondo-stage-\(job.id.uuidString)-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            stage = staging
            var st = stat()
            guard staging.path.withCString({ lstat($0, &st) }) == 0, st.st_mode & S_IFMT == S_IFDIR else {
                throw QueueFailure.message("Invalid staging directory")
            }
            stageIdentity = (st.st_dev, st.st_ino)
            let outputs = try operation(job, staging)
            guard ledger.job(job.id)?.cancelRequested != true else { throw RondoCancelled() }
            guard QueueFileVersion.read(job.sourcePath) == job.sourceVersion else {
                throw QueueFailure.message("Source changed while processing; output was not published")
            }
            guard configuration() == job.configuration else {
                throw QueueFailure.message("Conversion settings changed during processing; output was not published")
            }
            if outputs.isEmpty && job.operationID == "utf8" {
                try ledger.update(job.id) { $0.phase = .skipped; $0.note = "Already UTF-8" }
                cleanupStage()
                return ledger.job(job.id)
            }
            guard outputs.count == 1, let out = outputs.first?.standardizedFileURL,
                  out.deletingLastPathComponent().resolvingSymlinksInPath().path == staging.resolvingSymlinksInPath().path,
                  let version = QueueFileVersion.read(out.path) else {
                throw QueueFailure.message("Operation did not produce exactly one regular staged file")
            }
            let handle = try FileHandle(forWritingTo: out)
            try handle.synchronize(); try handle.close()
            let plan = QueuePublishPlan(stagedPath: out.path, version: version,
                                        destinationPath: uniqueDestination(dest, out.lastPathComponent).path,
                                        stageDevice: Int64(st.st_dev), stageInode: UInt64(st.st_ino))
            // A failed fsync can leave a manifest on disk: retain its stage.
            planPersisted = true
            try ledger.update(job.id) {
                guard !$0.cancelRequested else { throw RondoCancelled() }
                $0.plan = plan; $0.phase = .publishing; $0.note = nil
            }
        } catch {
            if !planPersisted { cleanupStage() }
            try stop(job, error: error)
            return ledger.job(job.id)
        }
        // Injection errors represent process termination, not a conversion failure.
        try afterPlan?()
        if let latest = ledger.job(job.id) { try completePublish(latest) }
        return ledger.job(job.id)
    }
    private func completePublish(_ job: QueueJob) throws {
        guard var plan = job.plan else {
            try ledger.update(job.id) { $0.phase = .failed; $0.note = "Missing publish manifest" }; return
        }
        let dir = URL(fileURLWithPath: job.outputDirectory, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        let staging = URL(fileURLWithPath: plan.stagedPath).standardizedFileURL.deletingLastPathComponent()
        let destinationDir = URL(fileURLWithPath: plan.destinationPath).standardizedFileURL.deletingLastPathComponent()
        guard staging.deletingLastPathComponent().resolvingSymlinksInPath().path == dir.path,
              staging.lastPathComponent.hasPrefix(".rondo-stage-" + job.id.uuidString + "-"),
              destinationDir.resolvingSymlinksInPath().path == dir.path else {
            try ledger.update(job.id) { $0.phase = .failed; $0.note = "Invalid publish paths; review manually" }; return
        }
        let stageStamp = QueueFileVersion.read(plan.stagedPath)
        let dest = QueueFileVersion.read(plan.destinationPath)
        if stageStamp == nil && plan.version.samePublishedFile(dest) {
            try finish(job.id, plan: plan); return
        }
        guard plan.version.samePublishedFile(stageStamp) else {
            try ledger.update(job.id) { $0.phase = .failed; $0.note = "Staged result missing or modified; review manually" }; return
        }
        var stageDirectory = stat()
        guard staging.path.withCString({ lstat($0, &stageDirectory) }) == 0,
              stageDirectory.st_mode & S_IFMT == S_IFDIR,
              plan.stageDevice.map({ $0 == Int64(stageDirectory.st_dev) }) ?? true,
              plan.stageInode.map({ $0 == UInt64(stageDirectory.st_ino) }) ?? true else {
            try ledger.update(job.id) { $0.phase = .failed; $0.note = "Invalid staging directory" }; return
        }
        for _ in 0..<100 {
            let code = plan.stagedPath.withCString { from in
                plan.destinationPath.withCString { to in renamex_np(from, to, UInt32(RENAME_EXCL)) }
            }
            if code == 0 {
                try afterRename?()
                try finish(job.id, plan: plan)
                return
            }
            if errno == EEXIST {
                plan.destinationPath = uniqueDestination(dir, URL(fileURLWithPath: plan.stagedPath).lastPathComponent).path
                try ledger.update(job.id) { $0.plan = plan }
                continue
            }
            let error = queuePOSIX("publish")
            // Preserve manifest for manual retry. Never rerun a completed conversion.
            try ledger.update(job.id) {
                let attempts = ($0.publishAttempts ?? 0) + 1
                $0.publishAttempts = attempts
                $0.note = error.localizedDescription
                if attempts < QueueLedger.maxAttempts && Self.isTransient(error) {
                    $0.notBefore = now().addingTimeInterval(attempts == 1 ? 2 : 8)
                } else { $0.phase = .failed }
            }
            return
        }
        try ledger.update(job.id) { $0.phase = .failed; $0.note = "Too many output-name collisions" }
    }
    private func finish(_ id: UUID, plan: QueuePublishPlan) throws {
        guard let v = QueueFileVersion.read(plan.destinationPath), plan.version.samePublishedFile(v) else {
            try ledger.update(id) { $0.phase = .failed; $0.note = "Published file changed before verification" }; return
        }
        try ledger.update(id) {
            $0.phase = .succeeded; $0.outputPath = plan.destinationPath; $0.outputVersion = v
            $0.plan = nil; $0.note = nil; $0.notBefore = nil
        }
        // Only remove the now empty stage created for this job; no recursive delete.
        let parent = URL(fileURLWithPath: plan.stagedPath).deletingLastPathComponent()
        var st = stat()
        if let device = plan.stageDevice, let inode = plan.stageInode,
           parent.path.withCString({ lstat($0, &st) }) == 0, st.st_mode & S_IFMT == S_IFDIR,
           device == Int64(st.st_dev), inode == UInt64(st.st_ino) {
            _ = parent.path.withCString { rmdir($0) }
        }
    }
    private func stop(_ job: QueueJob, error: Error) throws {
        try ledger.update(job.id) { current in
            current.note = error.localizedDescription
            if error is RondoCancelled || current.cancelRequested { current.phase = .cancelled }
            else if current.attempts < QueueLedger.maxAttempts && Self.isTransient(error) {
                current.phase = .retrying
                current.notBefore = now().addingTimeInterval(current.attempts == 1 ? 2 : 8)
            } else { current.phase = .failed }
        }
    }
    static func isTransient(_ error: Error) -> Bool {
        if let typed = error as? QueueFailure { return typed.temporary }
        let ns = error as NSError
        let underlying = (ns.userInfo[NSUnderlyingErrorKey] as? NSError) ?? ns
        return underlying.domain == NSPOSIXErrorDomain &&
            [EINTR, EAGAIN, EBUSY, ETIMEDOUT].contains(Int32(underlying.code))
    }
    private func uniqueDestination(_ dir: URL, _ filename: String) -> URL {
        let f = URL(fileURLWithPath: filename)
        // Do not follow dangling symlinks: lstat detects those too.
        let root = f.deletingPathExtension().lastPathComponent, ext = f.pathExtension
        for n in 1...100_000 {
            let name = n == 1 ? root : "\(root) (\(n))"
            let u = dir.appendingPathComponent(ext.isEmpty ? name : "\(name).\(ext)")
            var st = stat()
            if u.path.withCString({ lstat($0, &st) }) != 0 && errno == ENOENT { return u }
        }
        return dir.appendingPathComponent(UUID().uuidString + (ext.isEmpty ? "" : "." + ext))
    }
}


/// App integration. All UI notifications are sent on the main queue.
final class DurableQueue: ObservableObject {
    static let shared = DurableQueue()
    @Published private(set) var jobs: [QueueJob] = []
    @Published private(set) var error: String?
    private(set) var ledger: QueueLedger?
    private var executor: QueueExecutor?
    private let worker = DispatchQueue(label: "rondo.durable-queue", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var started = false
    private(set) var isolated = false
    private var observer: NSObjectProtocol?

    static func settingsSignature() -> String {
        // Refuse to silently change a recovered job's effective quality/engine.
        ["queue-op-v1", CLI.version, Prefs.shared.docEngine.rawValue, Prefs.shared.language.rawValue,
         String(Settings.imageQuality), String(Settings.webMaxSize), Settings.videoCRF].joined(separator: "|")
    }

    static func operation(_ id: String, for file: URL) -> Operation? {
        Mode.allCases.lazy.flatMap { Catalog.allOperations(Kind.of(file), $0) }
            .first { $0.id == id && $0.durable && !$0.interactive }
    }

    private init() {}
    func start(directory: URL? = nil) {
        guard !started else { return }
        started = true
        isolated = directory != nil
        do {
            let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Rondo/Queue", isDirectory: true)
            let store = try QueueLedger(directory: base)
            try store.recover()
            ledger = store
            jobs = store.snapshot().jobs
            let runner = QueueExecutor(ledger: store, configuration: Self.settingsSignature) { job, stage in
                guard let op = Self.operation(job.operationID, for: job.url) else {
                    throw QueueFailure.message("Operation unavailable; check the engine and retry manually")
                }
                let previous = Paths.overrideOutput
                Paths.overrideOutput = stage
                defer { Paths.overrideOutput = previous }
                return try op.perform([job.url])
            }
            runner.onClaim = { [weak self] in
                DispatchQueue.main.async { self?.refresh() }
            }
            executor = runner
            let t = DispatchSource.makeTimerSource(queue: worker)
            t.schedule(deadline: .now(), repeating: .milliseconds(500), leeway: .milliseconds(50))
            t.setEventHandler { [weak self] in self?.tick() }
            timer = t; t.resume()
            observer = NotificationCenter.default.addObserver(forName: Runner.finished, object: nil, queue: .main) { [weak self] n in
                guard let outputs = n.userInfo?["outputs"] as? [URL] else { return }
                // Legacy one-off actions may produce outputs within a watched folder.
                do { try self?.ledger?.noteExternalOutput(outputs) } catch { self?.report(error) }
            }
        } catch { report(error) }
    }
    private func tick() {
        guard let executor, let ledger else { return }
        do {
            let before = ledger.snapshot().jobs
            guard before.contains(where: { [.waiting, .retrying, .publishing].contains($0.phase) &&
                                           ($0.notBefore ?? .distantPast) <= Date() }) else { return }
            // Publish a working indicator while the synchronous engine runs.
            DispatchQueue.main.async { Runner.setDurableBusy(true) }
            let job = try executor.runOne()
            DispatchQueue.main.async {
                self.refresh()
                Runner.setDurableBusy(self.jobs.contains { !$0.phase.terminal })
                if let job, job.phase.terminal { self.reportCompletion(job) }
            }
        } catch {
            timer?.cancel()
            DispatchQueue.main.async { self.report(error); Runner.setDurableBusy(false) }
        }
    }
    func refresh() { jobs = ledger?.snapshot().jobs ?? [] }
    func stop() { timer?.cancel(); timer = nil; if let observer { NotificationCenter.default.removeObserver(observer) } }

    private func reportCompletion(_ job: QueueJob) {
        if isolated { return }
        if let result = job.outputPath {
            let url = URL(fileURLWithPath: result)
            Prefs.shared.remember(url)
            NotificationCenter.default.post(name: Runner.finished, object: nil, userInfo: ["inputs": [job.url], "outputs": [url]])
            if job.watchKey == nil {
                Toast.show(L("Готово", "Done") + " · " + job.title, sub: url.lastPathComponent, files: [url]) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                if Prefs.shared.revealResult { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        } else if job.phase == .failed {
            Toast.show(L("Ошибка в очереди", "Queue error") + " · " + job.title,
                       sub: job.url.lastPathComponent + ": " + (job.note ?? ""), error: true)
        }
    }
    func report(_ e: Error) {
        error = e.localizedDescription
        if !isolated { Toast.show(L("Очередь Rondo", "Rondo queue"), sub: e.localizedDescription, error: true) }
    }

    func submit(_ op: Operation, files: [URL]) throws {
        if !started { start() }
        guard let ledger else { throw QueueFailure.message(error ?? "Queue unavailable") }
        let batch = UUID(), config = Self.settingsSignature()
        var records: [QueueJob] = []
        var invalid: [String] = []
        for f in files {
            let path = f.standardizedFileURL.path
            guard let stamp = QueueFileVersion.read(path) else { invalid.append(f.lastPathComponent); continue }
            let destination = (isolated ? f.deletingLastPathComponent() : Paths.dir(for: f)).standardizedFileURL.path
            records.append(QueueJob(id: UUID(), batch: batch, sourcePath: path, sourceVersion: stamp,
                                    operationID: op.id, title: op.title, outputDirectory: destination,
                                    watchKey: nil, configuration: config))
        }
        guard !records.isEmpty else { throw QueueFailure.message("No selected regular files are available") }
        _ = try ledger.enqueue(records); refresh(); Runner.setDurableBusy(true)
        let extra = invalid.isEmpty ? "" : " · " + L("Пропущено: ", "Skipped: ") + invalid.joined(separator: ", ")
        if !isolated {
            Toast.show(L("Добавлено в очередь", "Added to queue"), sub: "\(records.count) · \(op.title)" + extra) { AppDelegate.shared?.openQueue() }
        }
    }

    func submitWatch(key: String, file: URL, version: QueueFileVersion, rule: WatchRule, op: Operation?) throws {
        guard let ledger else { throw QueueFailure.message(error ?? "Queue unavailable") }
        var job = QueueJob(id: UUID(), batch: UUID(), sourcePath: file.standardizedFileURL.path,
                           sourceVersion: version, operationID: op?.id ?? rule.action,
                           title: op?.title ?? rule.action, outputDirectory: rule.outputFolder.standardizedFileURL.path,
                           watchKey: key, configuration: Self.settingsSignature())
        if op == nil || op?.durable != true {
            job.phase = .skipped; job.note = "No restart-safe operation for this rule/input"
        }
        let added = try ledger.enqueue([job])
        if !added.isEmpty { refresh(); if !job.phase.terminal { Runner.setDurableBusy(true) } }
    }
    func retry(_ id: UUID) {
        do { guard let ledger else { throw QueueFailure.message("Queue unavailable") }
            try ledger.retry(id, configuration: Self.settingsSignature()); error = nil; refresh(); Runner.setDurableBusy(true)
        } catch { report(error) }
    }
    func retryStopped() {
        guard let ledger else { return }
        let stopped = ledger.snapshot().jobs.filter { [.failed, .cancelled].contains($0.phase) }
        var refused: [String] = []
        for job in stopped {
            do { try ledger.retry(job.id, configuration: Self.settingsSignature()) }
            catch { refused.append(job.url.lastPathComponent + ": " + error.localizedDescription) }
        }
        refresh()
        Runner.setDurableBusy(jobs.contains { !$0.phase.terminal })
        if !refused.isEmpty {
            report(QueueFailure.message(refused.joined(separator: "\n")))
        } else { error = nil }
    }
    func cancel() {
        do { try ledger?.cancelOutstanding(); refresh(); Runner.setDurableBusy(jobs.contains { !$0.phase.terminal }) } catch { report(error) }
    }
}

struct QueueView: View {
    @ObservedObject var queue = DurableQueue.shared
    private var pending: Int { queue.jobs.filter { !$0.phase.terminal }.count }
    private var hasStopped: Bool { queue.jobs.contains { $0.phase == .failed || $0.phase == .cancelled } }
    private var displayed: [QueueJob] {
        let newest = queue.jobs.reversed()
        let important: [QueueJob] = newest.filter { !$0.phase.terminal || $0.phase == .failed || $0.phase == .cancelled }
        let recent: [QueueJob] = Array(newest.filter { $0.phase == .succeeded || $0.phase == .skipped }.prefix(500))
        let combined: [QueueJob] = important + recent
        return combined.sorted { $0.created > $1.created }
    }
    private var header: some View {
        HStack {
            VStack(alignment: .leading) {
                Text(L("Очередь", "Queue")).font(.title2.bold())
                Text(L("В работе и ожидании: \(pending)", "Running and waiting: \(pending)")).foregroundStyle(.secondary)
            }
            Spacer()
            Button(L("Повторить ошибки", "Retry stopped")) { queue.retryStopped() }.disabled(!hasStopped)
            Button(L("Отменить очередь", "Cancel queue")) { queue.cancel() }.disabled(pending == 0)
        }
    }

    private func subtitle(_ job: QueueJob) -> String {
        let prefix: String = job.watchKey == nil ? "" : L("Папка · ", "Watch · ")
        let attempts: String = L("Попытки: ", "Attempts: ") + String(job.attempts)
        return prefix + [job.title, job.phase.title, attempts].joined(separator: " · ")
    }

    @ViewBuilder private func actions(_ job: QueueJob) -> some View {
        if job.phase == .failed || job.phase == .cancelled {
            Button(L("Повторить", "Retry")) { queue.retry(job.id) }
        } else if let output = job.outputPath, FileManager.default.fileExists(atPath: output) {
            Button(L("Показать", "Reveal")) {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: output)])
            }
        }
    }

    private func row(_ job: QueueJob) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(job.url.lastPathComponent).font(.headline).lineLimit(1)
                Text(subtitle(job)).font(.caption).foregroundStyle(.secondary)
                if let note = job.note { Text(note).font(.caption).lineLimit(3).textSelection(.enabled) }
            }
            Spacer()
            actions(job)
        }.padding(.vertical, 3)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let error = queue.error { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
            List(displayed) { job in row(job) }
            Text(L("Задания сохраняются после перезапуска. Показаны активные, ошибки и последние 500 завершённых.",
                   "Jobs survive restart. Showing active jobs, errors and the latest 500 completed jobs."))
                .font(.caption).foregroundStyle(.secondary)
        }.padding(16).frame(minWidth: 550, minHeight: 350)
    }
}
