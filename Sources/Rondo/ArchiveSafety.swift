import Foundation

/// Extract only ordinary files and directories to a private staging folder.
/// Reject links/unsafe member paths before any extractor runs; an extraction
/// error must never publish a partial folder (or a link outside the result).
enum ArchiveSafety {
    private static let unsafe = RondoError(L("Архив содержит небезопасные пути или ссылки", "Archive contains unsafe paths or links"))

    static func extract(_ source: URL, to destination: URL) throws {
        let listing = try Tools.run("/usr/bin/bsdtar", ["-tf", source.path])
        for raw in listing.split(separator: "\n", omittingEmptySubsequences: true) {
            let item = raw.replacingOccurrences(of: "\\", with: "/")
            let parts = item.split(separator: "/", omittingEmptySubsequences: false)
            guard !item.hasPrefix("/"), !parts.contains(".."),
                  item.range(of: "^[A-Za-z]:", options: .regularExpression) == nil else { throw unsafe }
        }
        let details = try Tools.run("/usr/bin/bsdtar", ["-tvf", source.path])
        for row in details.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let kind = row.first, kind == "-" || kind == "d",
                  !row.contains(" link to ") else { throw unsafe }
        }
        let fm = FileManager.default
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".rondo-archive-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        let ext = source.pathExtension.lowercased()
        if ext == "zip" {
            try Tools.run("/usr/bin/ditto", ["-x", "-k", source.path, staging.path])
        } else if ext == "7z", let sz = Tools.sevenZip {
            try Tools.run(sz, ["x", "-bd", "-o" + staging.path, source.path])
        } else {
            try Tools.run("/usr/bin/bsdtar", ["-xf", source.path, "-C", staging.path])
        }
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey]
        guard let items = fm.enumerator(at: staging, includingPropertiesForKeys: keys) else { throw unsafe }
        for case let file as URL in items {
            let values = try file.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true || (values.isRegularFile != true && values.isDirectory != true) { throw unsafe }
        }
        try fm.moveItem(at: staging, to: destination)
    }
}
