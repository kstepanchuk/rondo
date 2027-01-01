import AppKit

enum QueueTests {
    private static let fm = FileManager.default
    private static func require(_ value: @autoclosure () -> Bool, _ label: String) throws {
        guard value() else { throw QueueFailure.message("FAIL: " + label) }
        print("PASS  " + label)
    }
    private static func directory(_ root: URL, _ name: String) throws -> URL {
        let d = root.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    private static func fixture(_ root: URL, _ name: String, _ text: String = "name,city\nАнна,Курган\n") throws -> URL {
        let f = root.appendingPathComponent(name)
        try Data(text.utf8).write(to: f); return f
    }
    private static func job(_ f: URL, out: URL, batch: UUID = UUID(), watch: String? = nil, config: String = "v1") -> QueueJob {
        QueueJob(id: UUID(), batch: batch, sourcePath: f.path, sourceVersion: QueueFileVersion.read(f.path)!,
                 operationID: "test", title: "Test", outputDirectory: out.path, watchKey: watch, configuration: config)
    }
    private static func produced(_ job: QueueJob, stage: URL) throws -> [URL] {
        let f = stage.appendingPathComponent(job.url.deletingPathExtension().lastPathComponent + ".json")
        try Data("result".utf8).write(to: f)
        return [f]
    }


    /// Test the actual process-death boundary: shell script invokes this twice with a
    /// fresh fixture directory. The first process terminates without deinit/cleanup.
    static func crashFixture(_ root: URL, point: String) throws {
        if point != "resume" {
            guard ["plan", "rename"].contains(point), !fm.fileExists(atPath: root.path) else {
                throw QueueFailure.message("Use a fresh crash fixture and plan/rename point")
            }
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            let f = try fixture(root, "fixture.csv"), out = try directory(root, "out")
            let ledger = try QueueLedger(directory: root.appendingPathComponent("journal"))
            let j = job(f, out: out)
            try ledger.enqueue([j])
            let executor = QueueExecutor(ledger: ledger, configuration: { "v1" }, operation: produced)
            if point == "plan" { executor.afterPlan = { _exit(42) } }
            else { executor.afterRename = { _exit(42) } }
            _ = try executor.runOne()
            throw QueueFailure.message("Crash injection did not execute")
        }
        let ledger = try QueueLedger(directory: root.appendingPathComponent("journal"))
        try ledger.recover()
        try require(ledger.snapshot().jobs.first?.phase == .publishing, "process death left durable publish manifest")
        let executor = QueueExecutor(ledger: ledger, configuration: { "v1" }) { _,_ in
            throw QueueFailure.message("Conversion must not run again after process-death publish")
        }
        _ = try executor.runOne()
        let files = try fm.contentsOfDirectory(at: root.appendingPathComponent("out"), includingPropertiesForKeys: nil,
                                               options: [.skipsHiddenFiles])
        try require(ledger.snapshot().jobs.first?.phase == .succeeded && files.count == 1, "process restart completes exactly one output")
        let data = try Data(contentsOf: files[0])
        try require(data == Data("result".utf8), "published content verified")
    }

    static func run(_ root: URL) throws {
        // All artifacts are in an explicitly supplied new fixture directory.
        guard !fm.fileExists(atPath: root.path) else { throw QueueFailure.message("Use a new queue test directory") }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let input = try directory(root, "in"), out = try directory(root, "out")
        let p = try fixture(input, "первый.csv"), q = try fixture(input, "bad.csv"), r = try fixture(input, "next.csv")
        let journal = try directory(root, "journal")
        var ledger: QueueLedger? = try QueueLedger(directory: journal)
        do {
            _ = try QueueLedger(directory: journal)
            throw QueueFailure.message("duplicate process acquired journal")
        } catch { try require(error.localizedDescription.contains("Another"), "exclusive process lock") }

        let batch = UUID()
        let a = job(p, out: out, batch: batch), b = job(q, out: out, batch: batch), c = job(r, out: out, batch: batch)
        try ledger!.enqueue([a,b,c])
        var clock = Date(), calls: [UUID: Int] = [:]
        var engine: QueueExecutor? = QueueExecutor(ledger: ledger!, configuration: { "v1" }) { j, stage in
            calls[j.id, default: 0] += 1
            if j.id == a.id && calls[j.id] == 1 { throw QueueFailure.temporary("busy fixture") }
            if j.id == b.id { throw QueueFailure.message("invalid fixture") }
            return try produced(j, stage: stage)
        }
        engine!.now = { clock }
        _ = try engine!.runOne()
        try require(ledger!.job(a.id)?.phase == .retrying, "transient backoff")
        try require(ledger!.job(a.id)?.attempts == 1, "attempt persisted")
        _ = try engine!.runOne()
        try require(ledger!.job(b.id)?.phase == .failed, "permanent error is terminal")
        _ = try engine!.runOne()
        try require(ledger!.job(c.id)?.phase == .succeeded, "bad member does not abort remaining batch")
        try require(calls[b.id] == 1, "permanent error never auto-retried")
        let none = try engine!.runOne()
        try require(none == nil, "retry waits until deadline")
        clock = clock.addingTimeInterval(3)
        _ = try engine!.runOne()
        try require(ledger!.job(a.id)?.phase == .succeeded, "transient retry succeeds")
        try require(ledger!.job(a.id)?.attempts == 2, "bounded retry counts")

        try ledger!.retry(b.id, configuration: "v1")
        engine!.operation = produced
        _ = try engine!.runOne()
        try require(ledger!.job(b.id)?.phase == .succeeded, "manual retry of permanent failure")
        let dfile = try fixture(input, "same.csv")
        let d = job(dfile, out: out)
        try ledger!.enqueue([d])
        try Data("replacement".utf8).write(to: dfile)
        _ = try engine!.runOne()
        try require(ledger!.job(d.id)?.phase == .failed, "changed source is not executed")
        do { try ledger!.retry(d.id, configuration: "v1"); throw QueueFailure.message("changed source retried") }
        catch { try require(error.localizedDescription.contains("Source changed"), "manual retry refuses changed source") }

        // Repeated transient retries are bounded, with separate waiting periods.
        let e = job(try fixture(input,"alwaysbusy.csv"), out: out)
        try ledger!.enqueue([e])
        engine!.operation = { _,_ in throw QueueFailure.temporary("busy fixture") }
        for _ in 1...3 { _ = try engine!.runOne(); clock = clock.addingTimeInterval(10) }
        try require(ledger!.job(e.id)?.phase == .failed && ledger!.job(e.id)?.attempts == 3, "retry cap")

        // Crash before conversion completed: durable running record survives reload.
        let interrupted = job(try fixture(input,"interrupted.csv"), out: out)
        try ledger!.enqueue([interrupted])
        _ = try ledger!.next(now: clock)
        try require(ledger!.job(interrupted.id)?.phase == .running, "running journal before processing")
        engine = nil; ledger = nil
        ledger = try QueueLedger(directory: journal); try ledger!.recover()
        try require(ledger!.job(interrupted.id)?.phase == .waiting, "interrupted running job recovered")
        engine = QueueExecutor(ledger: ledger!, configuration: { "v1" }, operation: produced)
        _ = try engine!.runOne()
        try require(ledger!.job(interrupted.id)?.phase == .succeeded, "interrupted job resumed")

        // Crash at manifest boundary; pre-existing collision is not overwritten.
        let planned = job(try fixture(input,"planned.csv"), out: out)
        try ledger!.enqueue([planned])
        engine!.afterPlan = { throw QueueFailure.message("simulated termination before rename") }
        do { _ = try engine!.runOne(); throw QueueFailure.message("injection missed") } catch {
            try require(error.localizedDescription.contains("termination"), "crash before publish injected")
        }
        try require(ledger!.job(planned.id)?.phase == .publishing && ledger!.job(planned.id)?.outputPath == nil,
                    "never marked success prior to publish")
        let collision = URL(fileURLWithPath: ledger!.job(planned.id)!.plan!.destinationPath)
        try Data("keep".utf8).write(to: collision)
        engine = nil; ledger = nil
        ledger = try QueueLedger(directory: journal); try ledger!.recover()
        engine = QueueExecutor(ledger: ledger!, configuration: { "v1" }) { _,_ in
            throw QueueFailure.message("engine must not be repeated")
        }
        _ = try engine!.runOne()
        let pjob = ledger!.job(planned.id)!
        try require(pjob.phase == .succeeded && pjob.outputPath != collision.path, "manifest resumed with collision-safe filename")
        let collisionData = try Data(contentsOf: collision)
        try require(collisionData == Data("keep".utf8), "existing output preserved")

        // Crash immediately after atomic rename: destination inode proves publication.
        let renamed = job(try fixture(input,"renamed.csv"), out: out)
        try ledger!.enqueue([renamed])
        engine!.operation = produced
        engine!.afterRename = { throw QueueFailure.message("simulated termination after rename") }
        do { _ = try engine!.runOne(); throw QueueFailure.message("injection missed") } catch {
            try require(error.localizedDescription.contains("termination"), "crash after rename injected")
        }
        let manifest = ledger!.job(renamed.id)!.plan!
        try require(ledger!.job(renamed.id)?.phase == .publishing && fm.fileExists(atPath: manifest.destinationPath),
                    "rename completed, journal still publishing")
        engine = nil; ledger = nil
        ledger = try QueueLedger(directory: journal); try ledger!.recover()
        engine = QueueExecutor(ledger: ledger!, configuration: { "v1" }) { _,_ in
            throw QueueFailure.message("engine must not be repeated")
        }
        _ = try engine!.runOne()
        try require(ledger!.job(renamed.id)?.phase == .succeeded &&
                    ledger!.job(renamed.id)?.outputPath == manifest.destinationPath, "publish recovered idempotently")
        try require(!fm.fileExists(atPath: out.appendingPathComponent("renamed (2).json").path), "no duplicate after restart")

        // Mutation during engine execution: result stays unpublished and original preserved.
        let mid = try fixture(input,"midtreatment.csv")
        let m = job(mid, out: out)
        try ledger!.enqueue([m])
        engine!.operation = { j, stage in
            let files = try produced(j, stage: stage)
            try Data("updated input".utf8).write(to: j.url)
            return files
        }
        _ = try engine!.runOne()
        try require(ledger!.job(m.id)?.phase == .failed &&
                    !fm.fileExists(atPath: out.appendingPathComponent("midtreatment.json").path), "source mutation blocks publish")

        // Cancel before publication, and cancel a waiting sibling.
        let cancelled = job(try fixture(input,"cancel.csv"), out: out)
        let waiting = job(try fixture(input,"waiting.csv"), out: out)
        try ledger!.enqueue([cancelled, waiting])
        engine!.operation = { j, stage in
            let files = try produced(j, stage: stage)
            try ledger!.cancelOutstanding()
            return files
        }
        _ = try engine!.runOne()
        try require(ledger!.job(cancelled.id)?.phase == .cancelled && ledger!.job(waiting.id)?.phase == .cancelled, "cancel running and waiting")
        try require(!fm.fileExists(atPath: out.appendingPathComponent("cancel.json").path), "cancel publishes no result")

        let cfg = job(try fixture(input,"config.csv"), out: out, config: "old")
        try ledger!.enqueue([cfg]); _ = try engine!.runOne()
        try require(ledger!.job(cfg.id)?.phase == .failed, "changed settings require explicit retry")

        let wf = try fixture(input,"watch.csv")
        let w = job(wf, out: out, watch: "rule1")
        try ledger!.setBaseline("rule1", files: [p.path: QueueFileVersion.read(p.path)!])
        let first = try ledger!.enqueue([w])
        let duplicate = try ledger!.enqueue([job(wf, out: out, watch: "rule1")])
        try require(first.count == 1 && duplicate.isEmpty, "watch version deduplication")
        let oldBaseline = ledger!.snapshot().watchBaselines
        try ledger!.setBaseline("rule1", files: [:])
        try require(ledger!.snapshot().watchBaselines == oldBaseline, "watch baseline not reset")
        _ = try fixture(input,"watch.csv","same filename, new version")
        let newVersion = try ledger!.enqueue([job(wf, out: out, watch: "rule1")])
        try require(newVersion.count == 1, "replaced file creates new watch job")
        let published = ledger!.job(renamed.id)!
        try require(ledger!.wasProduced(published.outputPath!, version: published.outputVersion!), "known output is excluded from watches")
        engine = nil; ledger = nil
        ledger = try QueueLedger(directory: journal)
        try require(ledger!.snapshot().watchBaselines == oldBaseline, "baseline durable across restart")
        try require(ledger!.snapshot().jobs.contains { $0.id == w.id }, "watch job durable across restart")

        let sem = DispatchSemaphore(value: 0)
        Paths.overrideOutput = out
        var independent = false
        DispatchQueue.global().async { independent = Paths.overrideOutput == nil; sem.signal() }
        sem.wait()
        try require(independent && Paths.overrideOutput == out, "queue output override stays on operation thread")
        Paths.overrideOutput = nil

        print("OK durable queue failure-injection suite")
    }
}

