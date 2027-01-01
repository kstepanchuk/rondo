import Foundation

/// Extract only ordinary files and directories to a private staging folder.
/// Reject links/unsafe member paths before any extractor runs; an extraction
/// error must never publish a partial folder (or a link outside the result).
enum ArchiveSafety {
    private static let unsafe = RondoError(L("Архив содержит небезопасные пути или ссылки", "Archive contains unsafe paths or links"))

    static func extract(_ source: URL, to destination: URL) throws {
        // Preflight and extraction must inspect the same immutable private copy.
        // Never allow an archive replaced after listing to bypass validation.
        let fm = FileManager.default
        let work = destination.deletingLastPathComponent().appendingPathComponent(".rondo-archive-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: work) }
        let archive = work.appendingPathComponent("source." + source.pathExtension)
        guard QueueFileVersion.read(source.path) != nil else { throw unsafe }
        try fm.copyItem(at: source, to: archive)
        guard QueueFileVersion.read(archive.path) != nil else { throw unsafe }
        let listing = try Tools.run("/usr/bin/bsdtar", ["-tf", archive.path], timeout: 120)
        let names = listing.split(separator: "\n", omittingEmptySubsequences: true)
        let details = try Tools.run("/usr/bin/bsdtar", ["-tvf", archive.path], timeout: 120)
        let rows = details.split(separator: "\n", omittingEmptySubsequences: true)
        guard names.count == rows.count else { throw unsafe }
        var explicit = Set<String>()
        var files = Set<String>()
        var directories: [String: String] = [:]
        func folded(_ s: String) -> String {
            s.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        }
        for (raw, row) in zip(names, rows) {
            guard let kind = row.first, kind == "-" || kind == "d",
                  !row.contains(" link to ") else { throw unsafe }
            let item = String(raw)
            // bsdtar escapes non-printing characters with backslashes. Reject
            // ambiguous listing escapes and Windows-style member separators.
            guard !item.hasPrefix("/"), !item.contains("\\"), !item.contains("\r"),
                  item.range(of: "^[A-Za-z]:", options: .regularExpression) == nil else { throw unsafe }
            let parts = item.split(separator: "/").filter { $0 != "." }
            guard !parts.contains("..") else { throw unsafe }
            if parts.isEmpty { guard kind == "d" else { throw unsafe }; continue }
            let path = parts.joined(separator: "/")
            let key = folded(path)
            guard explicit.insert(key).inserted else { throw unsafe }
            for i in 1...parts.count {
                let name = parts.prefix(i).joined(separator: "/")
                let normalized = folded(name)
                let isDirectory = i < parts.count || kind == "d"
                if isDirectory {
                    guard !files.contains(normalized),
                          directories[normalized].map({ $0.utf8.elementsEqual(name.utf8) }) ?? true else { throw unsafe }
                    directories[normalized] = name
                } else {
                    guard directories[normalized] == nil else { throw unsafe }
                    files.insert(normalized)
                }
            }
        }
        let staging = work.appendingPathComponent("contents", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        // Use the same libarchive reader for listing and extraction, avoiding
        // discrepancies between ditto, 7z and bsdtar normalization.
        try Tools.run("/usr/bin/bsdtar", ["-xf", archive.path, "-C", staging.path])
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey]
        guard let items = fm.enumerator(at: staging, includingPropertiesForKeys: keys) else { throw unsafe }
        for case let file as URL in items {
            let values = try file.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true || (values.isRegularFile != true && values.isDirectory != true) { throw unsafe }
        }
        try fm.moveItem(at: staging, to: destination)
    }
}
