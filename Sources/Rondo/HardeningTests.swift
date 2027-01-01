import Foundation
import Darwin

/// Fixture-only tests; caller must supply a new directory.
enum HardeningTests {
    private static let fm = FileManager.default
    private static func check(_ condition: Bool, _ label: String) throws {
        guard condition else { throw RondoError(label) }
        print("PASS " + label)
    }

    static func run(_ root: URL) throws {
        guard OutputPublication.available(root) else { throw RondoError("Use a new fixture directory") }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("result.txt")
        let missing = root.appendingPathComponent("missing.txt")
        try fm.createSymbolicLink(at: file, withDestinationURL: missing)
        let result = try OutputPublication.run {
            let staged = try Paths.result(root, "result", "txt")
            try Data("new".utf8).write(to: staged)
            return [staged]
        }
        try check(result[0].lastPathComponent == "result (2).txt", "dangling symlink forces exclusive suffix")
        try check(try fm.destinationOfSymbolicLink(atPath: file.path) == missing.path, "dangling link unchanged")
        try check(OutputPublication.available(missing), "dangling target not created")

        do {
            _ = try OutputPublication.run {
                let staged = try Paths.result(root, "partial", "txt")
                try Data("partial".utf8).write(to: staged)
                throw RondoError("injected conversion failure")
            }
            throw RondoError("injection missed")
        } catch { try check(error.localizedDescription == "injected conversion failure", "partial failure propagated") }
        try check(OutputPublication.available(root.appendingPathComponent("partial.txt")), "partial output not published")
        try check(try fm.contentsOfDirectory(atPath: root.path).allSatisfy { !$0.hasPrefix(".rondo-output-") }, "private stages cleaned")

        let started = ProcessInfo.processInfo.systemUptime
        do {
            _ = try Tools.run("/bin/sh", ["-c", "trap '' TERM; while :; do :; done"], timeout: 0.2)
            throw RondoError("timeout missing")
        } catch { try check(error.localizedDescription.contains("timed out"), "TERM-ignoring external process timed out") }
        try check(ProcessInfo.processInfo.systemUptime - started < 8, "external timeout bounded")
        do {
            _ = try Tools.run("/usr/bin/yes", ["large"], timeout: 3, stdoutLimit: 1024)
            throw RondoError("output limit missing")
        } catch { try check(error.localizedDescription.contains("output limit"), "oversized stdout refused") }
        let echo = try Tools.run("/bin/echo", ["ok"], timeout: 3)
        try check(echo.trimmingCharacters(in: .whitespacesAndNewlines) == "ok", "normal stdout preserved")

        let source = root.appendingPathComponent("queue.txt")
        try Data("input".utf8).write(to: source)
        let actual = root.appendingPathComponent("actual", isDirectory: true)
        try fm.createDirectory(at: actual, withIntermediateDirectories: false)
        let alias = root.appendingPathComponent("alias", isDirectory: true)
        try fm.createSymbolicLink(at: alias, withDestinationURL: actual)
        let ledger = try QueueLedger(directory: root.appendingPathComponent("journal"))
        let job = QueueJob(id: UUID(), batch: UUID(), sourcePath: source.path, sourceVersion: QueueFileVersion.read(source.path)!,
                           operationID: "test", title: "Test", outputDirectory: alias.path, watchKey: nil, configuration: "v1")
        try ledger.enqueue([job])
        let runner = QueueExecutor(ledger: ledger, configuration: { "v1" }) { _, stage in
            let out = stage.appendingPathComponent("result.txt")
            try Data("queue result".utf8).write(to: out)
            return [out]
        }
        let completed = try runner.runOne()
        try check(completed?.phase == .succeeded, "queue canonical output parent")
        try check(try Data(contentsOf: actual.appendingPathComponent("result.txt")) == Data("queue result".utf8), "queue published correct bytes")
    }
}
