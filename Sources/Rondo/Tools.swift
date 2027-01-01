import AppKit
import Darwin

struct RondoError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum Tools {
    private static let searchPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
    /// Portable pre-release engines sit next to the app's executable, independently of PATH.
    /// Resolve the actual executable too, because the CLI may have been invoked through a symlink.
    private static var bundledEngines: URL? {
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let candidates = [
            Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/RondoEngines", isDirectory: true),
            exe.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Helpers/RondoEngines", isDirectory: true),
        ]
        return candidates.first {
            FileManager.default.fileExists(atPath: $0.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Resources/RondoEngineProvenance/manifest.json").path)
        }
    }

    private static let managedNames: Set<String> = ["ffmpeg", "ffmpeg-media", "ffprobe", "pandoc", "7zz", "7z", "cwebp", "ebook-convert", "soffice"]
    private static func bundledExecutable(_ name: String, in root: URL) -> String? {
        let path: String
        switch name {
        case "ebook-convert": path = "apps/calibre.app/Contents/MacOS/ebook-convert"
        case "soffice": path = "apps/LibreOffice.app/Contents/MacOS/soffice"
        case "7z", "7zz": path = "bin/7zz"
        default: path = "bin/" + name
        }
        let p = root.appendingPathComponent(path).path
        return FileManager.default.isExecutableFile(atPath: p) ? p : nil
    }

    static func find(_ names: String...) -> String? {
        if let root = bundledEngines {
            for name in names {
                if let p = bundledExecutable(name, in: root) { return p }
            }
            // In a portable build a missing engine must not silently fall back to the
            // developer's installed copy; this would hide an incomplete bundle.
            if names.allSatisfy({ managedNames.contains($0) }) { return nil }
        }
        for name in names {
            for dir in searchPaths {
                let p = "\(dir)/\(name)"
                if FileManager.default.isExecutableFile(atPath: p) { return p }
            }
        }
        // ffmpeg-full is keg-only in Homebrew. Detect its explicitly installed
        // executable without changing global symlinks or downloading anything.
        for name in names where ["ffmpeg", "ffmpeg-media", "ffprobe"].contains(name) {
            let bin = name == "ffmpeg-media" ? "ffmpeg" : name
            for prefix in ["/opt/homebrew", "/usr/local"] {
                let p = "\(prefix)/opt/ffmpeg-full/bin/\(bin)"
                if FileManager.default.isExecutableFile(atPath: p) { return p }
            }
        }
        return nil
    }

    static var ffmpeg: String? { find("ffmpeg") }
    static var pandoc: String? { find("pandoc") }
    static var sevenZip: String? { find("7zz", "7z") }
    /// Google's WebP encoder (brew install webp); macOS can read WebP but not write it.
    static var cwebp: String? { find("cwebp") }
    static var calibre: String? {
        if bundledEngines != nil { return find("ebook-convert") }
        let candidates = ["/Applications/calibre.app/Contents/MacOS/ebook-convert",
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/calibre.app/Contents/MacOS/ebook-convert").path]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? find("ebook-convert")
    }
    /// LibreOffice's open-source headless converter (Homebrew cask: libreoffice).
    static var libreOffice: String? {
        if bundledEngines != nil { return find("soffice") }
        let candidates = [
            "/Applications/LibreOffice.app/Contents/MacOS/soffice",
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Applications/LibreOffice.app/Contents/MacOS/soffice").path,
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? find("soffice")
    }

    static func hasApp(_ bundleID: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }
    static var word: Bool { hasApp("com.microsoft.Word") }
    static var excel: Bool { hasApp("com.microsoft.Excel") }
    static var powerPoint: Bool { hasApp("com.microsoft.Powerpoint") }
    static var keynote: Bool { hasApp("com.apple.Keynote") }

    /// True when Office documents should go through LibreOffice: chosen in Settings,
    /// or Auto/Office with no Office app for the job. False if LibreOffice is missing.
    static func useLibreOffice(insteadOf nativeAvailable: Bool) -> Bool {
        guard libreOffice != nil else { return false }
        // Auto prioritizes the self-contained document engine in the portable
        // pre-release. An explicit Office choice still honors native automation.
        if bundledEngines != nil { return Prefs.shared.docEngine != .office || !nativeAvailable }
        return Prefs.shared.docEngine == .libreOffice || !nativeAvailable
    }

    /// Runs a process, throwing with its stderr on failure. Returns stdout.
    private static let lock = NSLock()
    private static var running: [Process] = []
    private static var cancelled: Set<ObjectIdentifier> = []

    /// Stops every external tool that is running; their operations end with RondoCancelled.
    static func cancelAll() {
        lock.lock(); defer { lock.unlock() }
        for p in running { cancelled.insert(ObjectIdentifier(p)); if p.isRunning { p.terminate() } }
    }

    /// Bound both memory use and wall time, including inherited pipes held
    /// open by a child process. Never return truncated stdout to a parser.
    @discardableResult
    static func run(_ exe: String, _ args: [String], cwd: URL? = nil,
                    timeout: TimeInterval = 7200, stdoutLimit: Int = 64 * 1024 * 1024) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = cwd }
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        let handles = [out.fileHandleForReading, err.fileHandleForReading]
        for h in handles {
            let fd = h.fileDescriptor
            guard fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) != -1 else {
                throw RondoError("Cannot configure tool pipe")
            }
        }
        try p.run()
        lock.lock(); running.append(p); lock.unlock()
        defer {
            for h in handles { try? h.close() }
            lock.lock()
            running.removeAll { $0 === p }
            cancelled.remove(ObjectIdentifier(p))
            lock.unlock()
        }
        // Parent write ends must close, otherwise EOF depends on this process.
        try? out.fileHandleForWriting.close()
        try? err.fileHandleForWriting.close()
        var stdout = Data(), stderr = Data()
        var eof = [false, false]
        var overflow = false
        let clock = ProcessInfo.processInfo
        let deadline = clock.systemUptime + max(0.1, timeout)
        var stoppingAt: TimeInterval?
        var exitAt: TimeInterval?
        var stopped = false, timedOut = false
        var buffer = [UInt8](repeating: 0, count: 32_768)
        while true {
            // Limit each burst so constantly noisy children cannot starve the
            // timeout check or the other stream.
            for i in handles.indices where !eof[i] {
                for _ in 0..<32 {
                    let n = buffer.withUnsafeMutableBytes { read(handles[i].fileDescriptor, $0.baseAddress, $0.count) }
                    if n > 0 {
                        if i == 0 {
                            if n > stdoutLimit - stdout.count { overflow = true }
                            else { stdout.append(contentsOf: buffer.prefix(n)) }
                        } else {
                            stderr.append(contentsOf: buffer.prefix(n))
                            if stderr.count > 65_536 { stderr.removeFirst(stderr.count - 65_536) }
                        }
                    } else if n == 0 { eof[i] = true; break }
                    else if errno == EINTR { continue }
                    else { if errno != EAGAIN && errno != EWOULDBLOCK { eof[i] = true }; break }
                }
            }
            lock.lock(); stopped = stopped || cancelled.contains(ObjectIdentifier(p)); lock.unlock()
            let now = clock.systemUptime
            let active = p.isRunning
            if active {
                timedOut = timedOut || now >= deadline
                if stopped || timedOut || overflow {
                    if stoppingAt == nil { stoppingAt = now; p.terminate() }
                    else if let stoppingAt, now - stoppingAt >= 2 { kill(p.processIdentifier, SIGKILL) }
                }
                // A process in uninterruptible kernel I/O must not hold the UI
                // forever; termination has already been requested.
                if let stoppingAt, now - stoppingAt > 5 {
                    throw RondoError("Tool did not stop after termination")
                }
            } else {
                if exitAt == nil { exitAt = now }
                if eof.allSatisfy({ $0 }) { break }
                if let exitAt, now - exitAt > 2 {
                    throw RondoError("Tool left output pipes open after exit")
                }
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        p.waitUntilExit()
        if stopped { throw RondoCancelled() }
        if timedOut { throw RondoError("\((exe as NSString).lastPathComponent): timed out") }
        if overflow { throw RondoError("\((exe as NSString).lastPathComponent): output limit exceeded") }
        if p.terminationStatus != 0 {
            let msg = String(decoding: stderr, as: UTF8.self)
                .split(separator: "\n").suffix(3).joined(separator: "\n")
            throw RondoError("\((exe as NSString).lastPathComponent): \(msg)")
        }
        return String(decoding: stdout, as: UTF8.self)
    }

    static func ffmpeg(_ args: [String]) throws {
        guard let ff = ffmpeg else { throw RondoError(L("Нужен ffmpeg: brew install ffmpeg", "ffmpeg required: brew install ffmpeg")) }
        do {
            try run(ff, ["-hide_banner", "-loglevel", "error", "-nostdin", "-y",
                           "-protocol_whitelist", "file,pipe"] + args)
        } catch is RondoCancelled {
            if let partial = args.last { try? FileManager.default.removeItem(atPath: partial) }
            throw RondoCancelled()
        }
    }

    static func osascript(_ source: String) throws -> String {
        try run("/usr/bin/osascript", ["-e", source]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

/// Microsoft Office / Keynote automation. Office apps are sandboxed, so files are
/// staged through the shared Office group container to avoid "Grant access" prompts.
enum Office {
    private static var stage: URL {
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Group Containers/UBF8T346G9.Office/Rondo", isDirectory: true)
        let u = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// Copies `src` into a staging dir, runs `script(in, out)`, moves the result to `dest`.
    private static func staged(_ src: URL, outName: String, dest: URL,
                               _ script: (String, String) -> String) throws {
        let dir = stage
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = dir.appendingPathComponent("in." + src.pathExtension)
        let output = dir.appendingPathComponent(outName)
        try FileManager.default.copyItem(at: src, to: input)
        _ = try Tools.osascript(script(input.path, output.path))
        guard FileManager.default.fileExists(atPath: output.path) else {
            throw RondoError(L("Office не создал файл", "Office did not produce a file"))
        }
        try FileManager.default.moveItem(at: output, to: dest)
    }

    static func word(_ src: URL, to dest: URL, format: String) throws {
        // Use the native app when present; otherwise LibreOffice can export headlessly.
        if Tools.useLibreOffice(insteadOf: Tools.word) {
            return try libreOfficeConvert(src, to: dest, format: dest.pathExtension)
        }
        // format: "format PDF", "format document" (docx), "format rtf", "format plain text"
        try staged(src, outName: "out." + dest.pathExtension, dest: dest) { i, o in
            """
            tell application "Microsoft Word"
                set d to open file name \(Tools.quote(i))
                set d to active document
                save as d file name \(Tools.quote(o)) file format \(format)
                close d saving no
            end tell
            """
        }
    }

    static func excel(_ src: URL, to dest: URL, format: String) throws {
        // format: "PDF file format", "CSV file format", "Excel XML file format"
        if Tools.useLibreOffice(insteadOf: Tools.excel) {
            return try libreOfficeConvert(src, to: dest, format: dest.pathExtension)
        }
        // Excel reads a UTF-8 CSV without a byte-order mark in the legacy Mac encoding,
        // which garbles Cyrillic and other non-ASCII text. Hand it a copy with the BOM.
        var input = src
        let tmp = Paths.temp()
        defer { try? FileManager.default.removeItem(at: tmp) }
        if ["csv", "tsv"].contains(src.pathExtension.lowercased()), let data = try? Data(contentsOf: src),
           !data.starts(with: [0xEF, 0xBB, 0xBF]), String(data: data, encoding: .utf8) != nil {
            input = tmp.appendingPathComponent(src.lastPathComponent)
            try (Data([0xEF, 0xBB, 0xBF]) + data).write(to: input)
        }
        try staged(input, outName: "out." + dest.pathExtension, dest: dest) { i, o in
            """
            tell application "Microsoft Excel"
                open \(Tools.quote(i))
                set wb to active workbook
                save workbook as wb filename \(Tools.quote(o)) file format \(format) with overwrite
                close wb saving no
            end tell
            """
        }
    }

    static func presentationToPDF(_ src: URL, to dest: URL) throws {
        if Tools.useLibreOffice(insteadOf: Tools.powerPoint || Tools.keynote) {
            try libreOfficeConvert(src, to: dest, format: "pdf")
        } else if Tools.powerPoint {
            try staged(src, outName: "out.pdf", dest: dest) { i, o in
                """
                set outPath to (POSIX file \(Tools.quote(o))) as text
                tell application "Microsoft PowerPoint"
                    open \(Tools.quote(i))
                    set p to active presentation
                    save p in outPath as save as PDF
                    close p saving no
                end tell
                """
            }
        } else if Tools.keynote {
            let dir = Paths.temp()
            defer { try? FileManager.default.removeItem(at: dir) }
            let out = dir.appendingPathComponent("out.pdf")
            _ = try Tools.osascript("""
                tell application "Keynote"
                    set d to open POSIX file \(Tools.quote(src.path))
                    export d to POSIX file \(Tools.quote(out.path)) as PDF
                    close d saving no
                end tell
                """)
            try FileManager.default.moveItem(at: out, to: dest)
        } else {
            try libreOfficeConvert(src, to: dest, format: "pdf")
        }
    }

    /// Converts a document in an isolated LibreOffice profile and temporary output folder.
    /// This avoids GUI startup, profile-lock conflicts, and overwriting an existing result.
    private static func libreOfficeConvert(_ src: URL, to dest: URL, format: String) throws {
        guard let executable = Tools.libreOffice else {
            throw RondoError(L("Установите LibreOffice: brew install --cask libreoffice",
                               "Install LibreOffice: brew install --cask libreoffice"))
        }
        let work = Paths.temp()
        defer { try? FileManager.default.removeItem(at: work) }
        let input = work.appendingPathComponent(src.lastPathComponent)
        let outputDir = work.appendingPathComponent("output", isDirectory: true)
        let profileDir = work.appendingPathComponent("profile", isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: profileDir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: src, to: input)

        let profileURL = profileDir.absoluteURL
        _ = try Tools.run(executable, [
            "--headless", "--nologo", "--nodefault", "--nolockcheck", "--norestore",
            "-env:UserInstallation=\(profileURL.absoluteString)",
            "--convert-to", format, "--outdir", outputDir.path, input.path,
        ])
        let output = outputDir.appendingPathComponent(input.deletingPathExtension().lastPathComponent)
            .appendingPathExtension(format)
        guard FileManager.default.fileExists(atPath: output.path) else {
            throw RondoError(L("LibreOffice не создал файл", "LibreOffice did not produce a file"))
        }
        try FileManager.default.moveItem(at: output, to: dest)
    }
}
