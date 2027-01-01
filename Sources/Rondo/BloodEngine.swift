import Foundation

/// The experimental Blood core is a separately compiled helper, not a runtime dependency.
/// Never search PATH: the app executes only the helper installed alongside its own executable.
enum BloodEngine {
    static var isPreview: Bool {
        Bundle.main.object(forInfoDictionaryKey: "RondoReleaseChannel") as? String == "blood-preview"
    }

    static var executable: URL? {
        guard let directory = Bundle.main.executableURL?.deletingLastPathComponent() else { return nil }
        let helper = directory.appendingPathComponent("rondo-blood-core", isDirectory: false)
        return FileManager.default.isExecutableFile(atPath: helper.path) ? helper : nil
    }

    static var version: String? {
        guard let helper = executable else { return nil }
        return try? Tools.run(helper.path, ["--version"]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Returns false for formats or very large/legacy-encoded files still handled by Swift.
    /// A failed supported conversion does not silently fall back or write a partial result.
    @discardableResult
    static func convert(_ source: URL, to destination: URL, command: String) throws -> Bool {
        guard let helper = executable else {
            if isPreview { throw RondoError("Blood conversion engine is missing; reinstall the preview.") }
            return false
        }
        let attributes = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard attributes.isRegularFile == true, let size = attributes.fileSize, size <= 32 * 1024 * 1024 else { return false }
        // The helper deliberately uses UTF-8. Swift retains the existing legacy charset detection.
        guard let data = try? Data(contentsOf: source), String(data: data, encoding: .utf8) != nil else { return false }
        let output = try Tools.run(helper.path, [command, source.path])
        try output.write(to: destination, atomically: true, encoding: .utf8)
        return true
    }

    static func convertData(_ source: URL, to destination: URL) throws -> Bool {
        var input = source.pathExtension.lowercased()
        let output = destination.pathExtension.lowercased()
        if input == "tsv" { input = "csv" }
        if input == "yml" { input = "yaml" }
        let command = "\(input)-to-\(output)"
        let commands: Set<String> = ["csv-to-json", "json-to-csv", "yaml-to-json", "json-to-yaml", "csv-to-yaml", "yaml-to-csv"]
        guard commands.contains(command) else { return false }
        return try convert(source, to: destination, command: command)
    }
}
