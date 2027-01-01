import AppKit
import SwiftUI

/// Watch folders: new files that land in a folder are processed automatically,
/// results go into its "Готово" (Done) subfolder.
struct WatchRule: Codable, Identifiable, Hashable {
    var id = UUID()
    var path: String
    /// A target format understood by CLI.convertOp ("jpg", "pdf"…), or "utf8" / "compress".
    var action: String

    static let actions: [(String, String)] = [
        ("jpg", "→ JPG"), ("png", "→ PNG"), ("heic", "→ HEIC"), ("pdf", "→ PDF"), ("mp4", "→ MP4"),
        ("mp3", "→ MP3"), ("docx", "→ DOCX"), ("json", "→ JSON"), ("yaml", "→ YAML"),
        ("csv", "→ CSV"), ("vtt", "→ VTT"), ("srt", "→ SRT"), ("utf8", L("В UTF-8", "To UTF-8")), ("compress", L("Сжать", "Compress")),
    ]

    var folder: URL { URL(fileURLWithPath: path, isDirectory: true) }
    var outputFolder: URL {
        // Keep the historical folder if it already exists, otherwise use a stable
        // locale-independent name so toggling language cannot change a queue destination.
        let done = folder.appendingPathComponent("Done", isDirectory: true)
        let old = folder.appendingPathComponent("Готово", isDirectory: true)
        var directory: ObjCBool = false
        if !FileManager.default.fileExists(atPath: done.path),
           FileManager.default.fileExists(atPath: old.path, isDirectory: &directory), directory.boolValue { return old }
        return done
    }
    var queueKey: String { id.uuidString + "|" + folder.resolvingSymlinksInPath().standardizedFileURL.path + "|" + action }

    func operation(for kind: Kind) -> Operation? {
        switch action {
        case "utf8": return Catalog.operations(kinds: [kind], mode: .tools).first { $0.id == "utf8" }
        case "compress":
            return Catalog.operations(kinds: [kind], mode: .tools).first { ["web", "v-small", "pdf-small"].contains($0.id) }
        default: return CLI.convertOp(for: kind, to: action)
        }
    }
}

final class WatchFolders: ObservableObject {
    static let shared = WatchFolders()
    @Published var rules: [WatchRule] = [] {
        didSet { if persisted { save() }; restart() }
    }
    private var timer: Timer?
    private var observations: [String: [String: Observation]] = [:]
    private var active = false
    private var persisted = true
    private let queue = DurableQueue.shared
    private struct Observation { let version: QueueFileVersion; let firstSeen: Date }
    private init() {
        if let d = UserDefaults.standard.data(forKey: "watchRules"),
           let r = try? JSONDecoder().decode([WatchRule].self, from: d) { rules = r }
    }

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(rules), forKey: "watchRules") }
    func start() { active = true; restart() }
    /// Test entry point does not change user's actual watch rules or queue journal.
    func startTest(_ rule: WatchRule, directory: URL) {
        persisted = false; rules = [rule]
        queue.start(directory: directory); start()
    }
    func stopTest() { timer?.invalidate(); timer = nil; active = false; queue.stop() }

    private func restart() {
        timer?.invalidate(); timer = nil
        observations.removeAll()
        guard active && !rules.isEmpty else { return }
        if queue.ledger == nil { queue.start() }
        scan()
        // Periodic scan catches offline changes, dropped events, and writes that don't
        // change directory metadata. It schedules only one settling timer, not one per file.
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in self?.scan() }
        RunLoop.main.add(t, forMode: .common); timer = t
    }

    private func files(in folder: URL) -> [String: QueueFileVersion]? {
        guard let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                        options: [.skipsHiddenFiles]) else { return nil }
        return Dictionary(uniqueKeysWithValues: items.compactMap { file in
            let path = file.standardizedFileURL.path
            return QueueFileVersion.read(path).map { (path, $0) }
        })
    }

    private static func contains(_ parent: URL, _ item: URL) -> Bool {
        let p = parent.resolvingSymlinksInPath().standardizedFileURL.path
        let i = item.resolvingSymlinksInPath().standardizedFileURL.path
        return i == p || i.hasPrefix(p.hasSuffix("/") ? p : p + "/")
    }

    private func scan() {
        guard let ledger = queue.ledger else { return }
        let now = Date()
        // A watch rule on somebody else's Done folder would otherwise loop.
        // Exclude both historical localized names, and never scan a stage folder.
        let outputRoots = rules.flatMap { rule in
            [rule.folder.appendingPathComponent("Done", isDirectory: true),
             rule.folder.appendingPathComponent("Готово", isDirectory: true)]
        } + [FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appendingPathComponent("Rondo", isDirectory: true)]
        // Index historical identities once per scan, not once per file/rule.
        let snapshot = ledger.snapshot()
        struct Seen: Hashable { let key: String; let path: String; let version: QueueFileVersion }
        let seen = Set(snapshot.jobs.compactMap { job -> Seen? in
            guard let key = job.watchKey else { return nil }
            return Seen(key: key, path: job.sourcePath, version: job.sourceVersion)
        })
        var produced = snapshot.ignoredOutputs.mapValues { [$0] }
        for job in snapshot.jobs {
            if let path = job.outputPath, let version = job.outputVersion { produced[path, default: []].append(version) }
            if let plan = job.plan { produced[plan.destinationPath, default: []].append(plan.version) }
        }
        for rule in rules {
            let folder = rule.folder.resolvingSymlinksInPath()
            guard !outputRoots.contains(where: { Self.contains($0, folder) }),
                  !folder.pathComponents.contains(where: { $0.hasPrefix(".rondo-stage-") || $0.hasPrefix(".rondo-output-") }),
                  let entries = files(in: folder) else { continue }
            let key = rule.queueKey
            if snapshot.watchBaselines[key] == nil {
                // Initial content is a baseline only once, per rule version.
                do { try ledger.setBaseline(key, files: entries) } catch { queue.report(error) }
                continue
            }
            var observationsForRule = observations[key] ?? [:]
            observationsForRule = observationsForRule.filter { entries[$0.key] == $0.value.version }
            let baseline = snapshot.watchBaselines[key] ?? [:]
            for (path, version) in entries {
                guard baseline[path] != version,
                      !(produced[path]?.contains(where: { $0.samePublishedFile(version) }) ?? false),
                      !seen.contains(Seen(key: key, path: path, version: version)) else {
                    observationsForRule[path] = nil; continue
                }
                if let observed = observationsForRule[path], observed.version == version,
                   now.timeIntervalSince(observed.firstSeen) >= 2.0 {
                    let file = URL(fileURLWithPath: path)
                    // Revalidate after the settling period, before persisting the exact
                    // version in the queue; executor repeats the check before/after work.
                    guard QueueFileVersion.read(path) == version else { observationsForRule[path] = nil; continue }
                    do {
                        try queue.submitWatch(key: key, file: file, version: version, rule: rule, op: rule.operation(for: Kind.of(file)))
                        observationsForRule[path] = nil
                    } catch { queue.report(error); return }
                } else if observationsForRule[path] == nil {
                    observationsForRule[path] = Observation(version: version, firstSeen: now)
                }
            }
            observations[key] = observationsForRule
        }
    }

    func addRule() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = L("Наблюдать", "Watch")
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK, let url = p.url else { return }
        rules.append(WatchRule(path: url.standardizedFileURL.path, action: "jpg"))
    }
}


struct WatchFoldersSection: View {
    @ObservedObject private var w = WatchFolders.shared

    var body: some View {
        Section {
            ForEach($w.rules) { $rule in
                HStack {
                    Image(systemName: "folder")
                    Text(rule.folder.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        .help(rule.path)
                    Spacer()
                    Picker("", selection: $rule.action) {
                        ForEach(WatchRule.actions, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    .labelsHidden().frame(width: 130)
                    Button { w.rules.removeAll { $0.id == rule.id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                }
            }
            Button(L("Добавить папку…", "Add folder…")) { w.addRule() }
        } header: {
            Text(L("Папки-наблюдатели", "Watch folders"))
        } footer: {
            Text(L("Новые и изменённые файлы после остановки записи добавляются в очередь. Результат — в подпапке Done (или существующей «Готово»).",
                   "New and changed files enter the queue after settling. Results go to the Done subfolder."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
