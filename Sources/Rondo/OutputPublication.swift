import Foundation
import Darwin

/// A conversion writes only inside an exclusively-created private directory on
/// the result volume. The final name is chosen at rename time, never reserved by
/// a check followed by a public write. Returned URLs are the actual published paths.
final class OutputPublication {
    private struct Stage {
        let directory: URL
        let destination: URL
        let device: dev_t
        let inode: ino_t
    }
    private var stages: [Stage] = []
    private static let key = "rondo.outputPublication"
    static var current: OutputPublication? {
        Thread.current.threadDictionary[key] as? OutputPublication
    }

    static func run(_ body: () throws -> [URL]) throws -> [URL] {
        if current != nil { return try body() }
        let p = OutputPublication()
        Thread.current.threadDictionary[key] = p
        defer {
            Thread.current.threadDictionary.removeObject(forKey: key)
            p.cleanup()
        }
        let results = try body()
        return try results.map { try p.publish($0) }
    }

    func stage(_ destination: URL) throws -> URL {
        let parent = destination.deletingLastPathComponent().resolvingSymlinksInPath()
        let dir = parent.appendingPathComponent(".rondo-output-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
        var s = stat()
        guard dir.path.withCString({ lstat($0, &s) }) == 0, s.st_mode & S_IFMT == S_IFDIR else {
            throw RondoError("Cannot verify output staging directory")
        }
        stages.append(Stage(directory: dir, destination: parent, device: s.st_dev, inode: s.st_ino))
        return dir.appendingPathComponent(destination.lastPathComponent)
    }

    private func owns(_ stage: Stage) -> Bool {
        var s = stat()
        return stage.directory.path.withCString({ lstat($0, &s) }) == 0 &&
            s.st_mode & S_IFMT == S_IFDIR && s.st_dev == stage.device && s.st_ino == stage.inode
    }
    private func publish(_ url: URL) throws -> URL {
        let parent = url.deletingLastPathComponent().standardizedFileURL.path
        guard let stage = stages.first(where: { $0.directory.path == parent }) else { return url }
        guard owns(stage) else { throw RondoError("Output staging directory changed") }
        var s = stat()
        guard url.path.withCString({ lstat($0, &s) }) == 0,
              (s.st_mode & S_IFMT == S_IFREG || s.st_mode & S_IFMT == S_IFDIR) else {
            throw RondoError("Operation did not produce a regular file or folder")
        }
        let isDirectory = s.st_mode & S_IFMT == S_IFDIR
        let ext = isDirectory ? "" : url.pathExtension
        let base = isDirectory ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        return try Self.moveExclusive(url, into: stage.destination, base: base, ext: ext)
    }
    private func cleanup() {
        for s in stages where owns(s) { try? FileManager.default.removeItem(at: s.directory) }
    }

    /// lstat includes dangling symlinks; renamex_np(RENAME_EXCL) closes the
    /// check-to-use race even across independent running Rondo processes.
    static func available(_ url: URL) -> Bool {
        var s = stat()
        return url.path.withCString({ lstat($0, &s) }) != 0 && errno == ENOENT
    }
    static func moveExclusive(_ source: URL, into directory: URL, base: String, ext: String?, allowCrossVolume: Bool = false) throws -> URL {
        for n in 1...100_000 {
            let name = n == 1 ? base : "\(base) (\(n))"
            var dst = directory.appendingPathComponent(name)
            if let ext, !ext.isEmpty { dst = dst.appendingPathExtension(ext) }
            let code = source.path.withCString { from in dst.path.withCString { to in renamex_np(from, to, UInt32(RENAME_EXCL)) } }
            if code == 0 { return dst }
            let e = errno
            if e == EEXIST || e == ENOTEMPTY { continue }
            // Cross-volume user Moves use Foundation's non-replacing copy/delete;
            // it reports a conflict rather than overwriting an existing destination.
            if e == EXDEV && allowCrossVolume {
                do { try FileManager.default.moveItem(at: source, to: dst); return dst }
                catch let error as NSError {
                    if error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError { continue }
                    throw error
                }
            }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(e))
        }
        throw RondoError("Too many output-name collisions")
    }
}
