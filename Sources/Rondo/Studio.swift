import AppKit
import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Vision

struct RondoCancelled: LocalizedError {
    var errorDescription: String? { L("Отменено", "Cancelled") }
}

/// Picture editing windows, Live Photos, e-books and `rondo doctor`.
enum Studio {
    // MARK: Doctor

    static func doctor() -> String {
        let rows: [(String, Bool, String)] = [
            ("ffmpeg", Tools.ffmpeg != nil, "brew install ffmpeg"),
            ("HAP video", MediaExtras.hapAvailable, "optional FFmpeg HAP encoder"),
            ("HDR → SDR", MediaExtras.hdrAvailable, "optional FFmpeg zscale/tonemap filters"),
            ("pandoc", Tools.pandoc != nil, "brew install pandoc"),
            ("cwebp", Tools.cwebp != nil, "brew install webp"),
            ("7-Zip", Tools.sevenZip != nil, "brew install sevenzip"),
            ("calibre", Tools.calibre != nil, "brew install --cask calibre"),
            ("LibreOffice", Tools.libreOffice != nil, "brew install --cask libreoffice"),
            ("Microsoft Word", Tools.word, "optional"),
            ("Microsoft Excel", Tools.excel, "optional"),
            ("Microsoft PowerPoint", Tools.powerPoint, "optional"),
            ("Keynote", Tools.keynote, "optional"),
            ("AVIF", Images.canWriteAVIF, "needs a newer macOS"),
        ]
        let core = BloodEngine.version.map { "✓ Blood core: " + $0 } ?? (BloodEngine.isPreview ? "✗ Blood core missing" : "Swift core (stable)")
        return ([core] + rows.map { "\($0.1 ? "✓" : "✗") \($0.0)" + ($0.1 ? "" : "  → \($0.2)") }).joined(separator: "\n")
    }

    // MARK: E-books

    static func ebookOps(_ formats: [String]) -> [Operation] {
        guard let calibre = Tools.calibre else { return [] }
        return formats.map { title in
            Operation(id: "eb-" + title.lowercased(), title: title, symbol: "book") { urls in
                try urls.map { s in
                    let d = try Paths.out(for: s, ext: title.lowercased())
                    try Tools.run(calibre, [s.path, d.path])
                    return d
                }
            }
        }
    }

    // MARK: Edit window

    struct Edit {
        var width: Int?, height: Int?
        var turns = 0   // quarter turns clockwise
        var ext: String?
    }

    static func apply(_ e: Edit, _ src: URL, to dest: URL) throws {
        var img = try PhotoCrop.upright(src)
        for _ in 0..<(e.turns % 4) { img = try rotated(img) }
        let w = CGFloat(img.width), h = CGFloat(img.height)
        var nw = w, nh = h
        switch (e.width, e.height) {
        case let (a?, b?): nw = CGFloat(a); nh = CGFloat(b)
        case let (a?, nil): nw = CGFloat(a); nh = h * nw / w
        case let (nil, b?): nh = CGFloat(b); nw = w * nh / h
        default: break
        }
        if nw != w || nh != h {
            guard let c = context(Int(nw.rounded()), Int(nh.rounded())) else { throw RondoError(L("Ошибка размера", "Resize failed")) }
            c.interpolationQuality = .high
            c.draw(img, in: CGRect(x: 0, y: 0, width: c.width, height: c.height))
            guard let out = c.makeImage() else { throw RondoError(L("Ошибка размера", "Resize failed")) }
            img = out
        }
        try Images.write(img, to: dest, type: UTType(filenameExtension: dest.pathExtension) ?? .jpeg)
    }

    private static func context(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private static func rotated(_ img: CGImage) throws -> CGImage {
        guard let c = context(img.height, img.width) else { throw RondoError(L("Ошибка поворота", "Rotate failed")) }
        c.translateBy(x: 0, y: CGFloat(img.width))
        c.rotate(by: -.pi / 2)
        c.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        guard let out = c.makeImage() else { throw RondoError(L("Ошибка поворота", "Rotate failed")) }
        return out
    }

    private static func ask(_ url: URL) -> Edit? {
        var result: Edit?
        DispatchQueue.main.sync {
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.messageText = L("Правка картинки", "Edit picture")
            a.informativeText = url.lastPathComponent
            let w = NSTextField(), h = NSTextField()
            w.placeholderString = L("как есть", "as is"); h.placeholderString = L("по пропорции", "proportional")
            let fmt = NSPopUpButton(), rot = NSPopUpButton()
            fmt.addItems(withTitles: [L("Как у исходника", "Same as source"), "JPG", "PNG", "HEIC", "TIFF"])
            rot.addItems(withTitles: ["0°", "90°", "180°", "270°"])
            let grid = NSGridView(views: [
                [NSTextField(labelWithString: L("Ширина:", "Width:")), w],
                [NSTextField(labelWithString: L("Высота:", "Height:")), h],
                [NSTextField(labelWithString: L("Формат:", "Format:")), fmt],
                [NSTextField(labelWithString: L("Поворот:", "Rotate:")), rot],
            ])
            grid.frame = NSRect(x: 0, y: 0, width: 280, height: 120)
            w.widthAnchor.constraint(equalToConstant: 180).isActive = true
            a.accessoryView = grid
            a.addButton(withTitle: L("Сохранить копию", "Save a copy"))
            a.addButton(withTitle: L("Отмена", "Cancel"))
            guard a.runModal() == .alertFirstButtonReturn else { return }
            result = Edit(width: Int(w.stringValue), height: Int(h.stringValue), turns: rot.indexOfSelectedItem,
                          ext: fmt.indexOfSelectedItem == 0 ? nil : fmt.titleOfSelectedItem?.lowercased())
        }
        return result
    }

    static let edit = Operation(id: "edit", title: L("Правка…", "Edit…"), symbol: "slider.horizontal.3", interactive: true) { urls in
        guard let first = urls.first, let e = ask(first) else { return [] }
        return try urls.map { s in
            let d = try Paths.out(for: s, ext: e.ext ?? PhotoCrop.outputExt(s), suffix: L(" правка", " edited"))
            try apply(e, s, to: d)
            return d
        }
    }

    // MARK: Mosaic

    static let mosaic = Operation(id: "mosaic", title: L("Мозаика…", "Pixelate…"), symbol: "checkerboard.rectangle", interactive: true) { urls in
        var out: [URL] = []
        for s in urls {
            guard let r = MosaicWindow.edit(s) else { break }
            let d = try Paths.out(for: s, ext: PhotoCrop.outputExt(s), suffix: L(" мозаика", " hidden"))
            try obscure(s, rects: r.rects, blur: r.blur, to: d)
            out.append(d)
        }
        return out
    }

    /// `rects` are 0…1 of the upright image, origin top-left.
    static func obscure(_ src: URL, rects: [CGRect], blur: Bool, to dest: URL) throws {
        let cg = try PhotoCrop.upright(src)
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let base = CIImage(cgImage: cg)
        let amount = max(w, h) / 30
        let effect = blur
            ? base.clampedToExtent().applyingGaussianBlur(sigma: amount).cropped(to: base.extent)
            : base.clampedToExtent().applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: amount]).cropped(to: base.extent)
        var out = base
        for r in rects {
            let box = CGRect(x: r.minX * w, y: (1 - r.maxY) * h, width: r.width * w, height: r.height * h)
            out = effect.cropped(to: box).composited(over: out)
        }
        guard let final = CIContext().createCGImage(out, from: base.extent) else { throw RondoError(L("Ошибка записи", "Write failed")) }
        try Images.write(final, to: dest, type: UTType(filenameExtension: dest.pathExtension) ?? .jpeg)
    }

    static func faces(_ img: CGImage) -> [CGRect] {
        let req = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: img).perform([req])
        return (req.results ?? []).map {
            let b = $0.boundingBox
            return CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height).insetBy(dx: -b.width * 0.1, dy: -b.height * 0.1)
        }
    }

    // MARK: Live Photo

    static let liveToVideo = Operation(id: "live-video", title: L("Видео из Live", "Live to video"), symbol: "livephoto") { urls in
        try urls.map(extractLive)
    }

    /// The video of a Live Photo pair (.mov beside it), an iPhone .livp, or an Android Motion Photo.
    static func extractLive(_ s: URL) throws -> URL {
        let fm = FileManager.default
        let base = s.deletingPathExtension()
        for ext in ["mov", "MOV"] where fm.fileExists(atPath: base.appendingPathExtension(ext).path) {
            let d = try Paths.out(for: s, ext: "mov", suffix: " live")
            try fm.copyItem(at: base.appendingPathExtension(ext), to: d)
            return d
        }
        if s.pathExtension.lowercased() == "livp" {
            let tmp = Paths.temp()
            defer { try? fm.removeItem(at: tmp) }
            let contents = tmp.appendingPathComponent("contents", isDirectory: true)
            try ArchiveSafety.extract(s, to: contents)
            let items = try fm.contentsOfDirectory(at: contents, includingPropertiesForKeys: nil)
            guard let mov = items.first(where: { ["mov", "mp4"].contains($0.pathExtension.lowercased()) }) else {
                throw RondoError(L("В файле нет видео", "No video in this file"))
            }
            let d = try Paths.out(for: s, ext: mov.pathExtension.lowercased(), suffix: " live")
            try fm.copyItem(at: mov, to: d)
            return d
        }
        let data = try Data(contentsOf: s, options: .mappedIfSafe)
        var from = 1024
        while from < data.count, let r = data.range(of: Data("ftyp".utf8), in: from..<data.count) {
            let start = r.lowerBound - 4
            let brand = data.subdata(in: r.upperBound..<min(r.upperBound + 4, data.count))
            if String(decoding: brand, as: UTF8.self).hasPrefix("mp4") || String(decoding: brand, as: UTF8.self).hasPrefix("iso") || brand.starts(with: Data("qt".utf8)) {
                let d = try Paths.out(for: s, ext: "mp4", suffix: " live")
                try data.subdata(in: start..<data.count).write(to: d)
                return d
            }
            from = r.upperBound
        }
        throw RondoError(L("Это не Live Photo: видео не найдено", "Not a Live Photo: no video found"))
    }

    static let videoToLive = Operation(id: "to-live", title: L("В Live Photo", "To Live Photo"), symbol: "livephoto.badge.automatic") { urls in
        try urls.flatMap(makeLive)
    }

    /// A JPEG and a MOV sharing a content identifier: Photos pairs them when imported together.
    static func makeLive(_ s: URL) throws -> [URL] {
        let id = UUID().uuidString
        let parent = Paths.dir(for: s)
        let base = s.deletingPathExtension().lastPathComponent + " live"
        var stem = base
        for n in 1...100_000 {
            stem = n == 1 ? base : "\(base) (\(n))"
            if ["mov", "jpg"].allSatisfy({ OutputPublication.available(parent.appendingPathComponent(stem).appendingPathExtension($0)) }) { break }
        }
        let mov = try Paths.result(parent, stem, "mov")
        let jpg = mov.deletingPathExtension().appendingPathExtension("jpg")
        let tmp = Paths.temp()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let frame = tmp.appendingPathComponent("f.png")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        try Tools.ffmpeg(["-i", s.path, "-frames:v", "1", frame.path])
        try Tools.ffmpeg(["-i", s.path, "-t", "3", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-movflags", "use_metadata_tags",
                          "-metadata", "com.apple.quicktime.content.identifier=\(id)", "-f", "mov", mov.path])
        try Images.write(PhotoCrop.upright(frame), to: jpg, type: .jpeg,
                         properties: [kCGImagePropertyMakerAppleDictionary: ["17": id]])
        return [jpg, mov]
    }
}

// MARK: - Mosaic editor

private final class MosaicView: NSImageView {
    var rects: [CGRect] = [] { didSet { needsDisplay = true } }
    private var start: NSPoint?
    private var live: CGRect?
    var pixelSize = CGSize(width: 1, height: 1)

    var fit: CGRect {
        let s = min(bounds.width / pixelSize.width, bounds.height / pixelSize.height)
        let w = pixelSize.width * s, h = pixelSize.height * s
        return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }
    override func mouseDown(with e: NSEvent) { start = convert(e.locationInWindow, from: nil) }
    override func mouseDragged(with e: NSEvent) {
        guard let start else { return }
        let p = convert(e.locationInWindow, from: nil)
        live = CGRect(x: min(p.x, start.x), y: min(p.y, start.y), width: abs(p.x - start.x), height: abs(p.y - start.y)).intersection(fit)
        needsDisplay = true
    }
    override func mouseUp(with e: NSEvent) {
        if let l = live, l.width > 3, l.height > 3 {
            let f = fit
            rects.append(CGRect(x: (l.minX - f.minX) / f.width, y: (f.maxY - l.maxY) / f.height, width: l.width / f.width, height: l.height / f.height))
        }
        live = nil; start = nil; needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let f = fit
        let shown = rects.map { CGRect(x: f.minX + $0.minX * f.width, y: f.maxY - $0.maxY * f.height, width: $0.width * f.width, height: $0.height * f.height) } + (live.map { [$0] } ?? [])
        for r in shown {
            NSColor.systemRed.withAlphaComponent(0.3).setFill(); r.fill()
            NSColor.systemRed.setStroke(); NSBezierPath(rect: r).stroke()
        }
    }
}

private final class MosaicWindow: NSObject, NSWindowDelegate {
    private static var open: [MosaicWindow] = []
    private let view = MosaicView()
    private let style = NSSegmentedControl(labels: [L("Мозаика", "Pixelate"), L("Размытие", "Blur")], trackingMode: .selectOne, target: nil, action: nil)
    private let window: NSWindow
    private let image: CGImage
    private var done: (((rects: [CGRect], blur: Bool)?) -> Void)?

    static func edit(_ url: URL) -> (rects: [CGRect], blur: Bool)? {
        let sem = DispatchSemaphore(value: 0)
        var out: (rects: [CGRect], blur: Bool)?
        DispatchQueue.main.async {
            guard let img = try? PhotoCrop.upright(url) else { sem.signal(); return }
            let w = MosaicWindow(img, title: url.lastPathComponent) { out = $0; sem.signal() }
            open.append(w)
        }
        sem.wait()
        return out
    }

    private init(_ img: CGImage, title: String, done: @escaping ((rects: [CGRect], blur: Bool)?) -> Void) {
        image = img
        self.done = done
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 640), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = title
        window.isReleasedWhenClosed = false
        window.delegate = self
        view.image = NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height))
        view.imageScaling = .scaleProportionallyUpOrDown
        view.pixelSize = CGSize(width: img.width, height: img.height)
        style.selectedSegment = 0
        let hint = NSTextField(labelWithString: L("Обведите мышью, что скрыть", "Drag over what to hide"))
        let faces = NSButton(title: L("Найти лица", "Find faces"), target: self, action: #selector(findFaces))
        let clear = NSButton(title: L("Очистить", "Clear"), target: self, action: #selector(clearAll))
        let cancel = NSButton(title: L("Отмена", "Cancel"), target: self, action: #selector(cancelTapped))
        cancel.keyEquivalent = "\u{1b}"
        let ok = NSButton(title: L("Сохранить копию", "Save a copy"), target: self, action: #selector(okTapped))
        ok.keyEquivalent = "\r"
        let bar = NSStackView(views: [style, hint, NSView(), faces, clear, cancel, ok])
        let root = NSStackView(views: [view, bar])
        root.orientation = .vertical
        root.alignment = .width
        root.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        window.contentView = root
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func findFaces() { view.rects += Studio.faces(image) }
    @objc private func clearAll() { view.rects = [] }
    @objc private func cancelTapped() { finish(nil) }
    @objc private func okTapped() { finish((view.rects, style.selectedSegment == 1)) }
    func windowWillClose(_ n: Notification) { finish(nil, closing: true) }
    private func finish(_ r: (rects: [CGRect], blur: Bool)?, closing: Bool = false) {
        guard let d = done else { return }
        done = nil
        if !closing { window.close() }
        MosaicWindow.open.removeAll { $0 === self }
        d(r)
    }
}

// MARK: - Presets

struct Preset: Codable {
    var id = UUID().uuidString
    var title: String
    var kind: String      // "image", "video", "audio"
    var ext: String
    var height: Int?      // video height or image width
    var mute = false
    var bitrate: Int?     // audio kbps
}

enum Presets {
    private static let key = "presets"
    static var all: [Preset] {
        get { (UserDefaults.standard.data(forKey: key)).flatMap { try? JSONDecoder().decode([Preset].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }
    private static func name(_ k: Kind) -> String { k == .image ? "image" : k == .video ? "video" : "audio" }

    static func ops(_ k: Kind) -> [Operation] {
        all.filter { $0.kind == name(k) }.map { p in
            Operation(id: "pr-" + p.id, title: p.title, symbol: "star") { urls in
                try urls.map { s in
                    let d = try Paths.out(for: s, ext: p.ext, suffix: " " + p.title)
                    try run(p, s, to: d)
                    return d
                }
            }
        }
    }

    static func run(_ p: Preset, _ s: URL, to d: URL) throws {
        if p.kind == "image" { return try Studio.apply(Studio.Edit(width: p.height, height: nil), s, to: d) }
        var args = ["-i", s.path]
        if p.kind == "audio" {
            args += ["-vn"]
            if let b = p.bitrate, p.ext != "wav", p.ext != "flac" { args += ["-b:a", "\(b)k"] }
        } else {
            if let h = p.height { args += ["-vf", "scale=-2:\(h)"] }
            if p.mute { args.append("-an") }
        }
        try Tools.ffmpeg(args + [d.path])
    }

    static func manage(_ k: Kind) -> [Operation] {
        let kind = name(k)
        var ops = [Operation(id: "preset-new", title: L("Новый пресет…", "New preset…"), symbol: "star.badge.plus", interactive: true) { _ in
            DispatchQueue.main.sync { create(kind) }
            return []
        }]
        if all.contains(where: { $0.kind == kind }) {
            ops.append(Operation(id: "preset-del", title: L("Удалить пресет…", "Delete preset…"), symbol: "star.slash", interactive: true) { _ in
                DispatchQueue.main.sync { remove(kind) }
                return []
            })
        }
        return ops
    }

    private static func create(_ kind: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = L("Новый пресет", "New preset")
        a.informativeText = L("Появится на колесе конвертации", "It appears on the Convert wheel")
        let name = NSTextField(), size = NSTextField(), mute = NSButton(checkboxWithTitle: L("Без звука", "Muted"), target: nil, action: nil)
        let fmt = NSPopUpButton()
        fmt.addItems(withTitles: kind == "image" ? ["jpg", "png", "heic"] : kind == "video" ? ["mp4", "mov", "webm"] : ["mp3", "m4a", "ogg", "flac"])
        size.placeholderString = kind == "image" ? L("ширина, px", "width, px") : kind == "video" ? L("высота, напр. 720", "height, e.g. 720") : L("битрейт, kbps", "bitrate, kbps")
        var rows: [[NSView]] = [[NSTextField(labelWithString: L("Название:", "Name:")), name],
                                [NSTextField(labelWithString: L("Формат:", "Format:")), fmt],
                                [NSTextField(labelWithString: L("Размер:", "Size:")), size]]
        if kind == "video" { rows.append([NSView(), mute]) }
        let grid = NSGridView(views: rows)
        grid.frame = NSRect(x: 0, y: 0, width: 280, height: CGFloat(rows.count) * 30)
        name.widthAnchor.constraint(equalToConstant: 190).isActive = true
        a.accessoryView = grid
        a.addButton(withTitle: L("Сохранить", "Save"))
        a.addButton(withTitle: L("Отмена", "Cancel"))
        guard a.runModal() == .alertFirstButtonReturn, let ext = fmt.titleOfSelectedItem else { return }
        let n = Int(size.stringValue)
        let title = name.stringValue.isEmpty ? ext.uppercased() + (n.map { " \($0)" } ?? "") : name.stringValue
        all.append(Preset(title: title, kind: kind, ext: ext, height: kind == "audio" ? nil : n, mute: mute.state == .on, bitrate: kind == "audio" ? n : nil))
    }

    private static func remove(_ kind: String) {
        NSApp.activate(ignoringOtherApps: true)
        let list = all.filter { $0.kind == kind }
        let a = NSAlert()
        a.messageText = L("Удалить пресет", "Delete preset")
        let pop = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 240, height: 26))
        pop.addItems(withTitles: list.map(\.title))
        a.accessoryView = pop
        a.addButton(withTitle: L("Удалить", "Delete"))
        a.addButton(withTitle: L("Отмена", "Cancel"))
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let id = list[pop.indexOfSelectedItem].id
        all.removeAll { $0.id == id }
    }
}

// MARK: - Edge dock

/// A slim tab near the right edge of the screen, set in from it: a drag that reaches
/// the very edge makes macOS switch Spaces. Drag files onto it and the wheel opens without a modifier.
enum EdgeDock {
    private static var panel: NSPanel?

    static func update() {
        guard Prefs.shared.edgeDock, let screen = NSScreen.main else {
            panel?.orderOut(nil); panel = nil
            return
        }
        guard panel == nil else { return }
        let f = screen.visibleFrame
        let p = NSPanel(contentRect: NSRect(x: f.maxX - 26, y: f.midY - 50, width: 10, height: 100),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.contentView = DockView()
        p.orderFrontRegardless()
        panel = p
    }
}

private final class DockView: NSView {
    override init(frame: NSRect) { super.init(frame: frame); registerForDraggedTypes([.fileURL]) }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.withAlphaComponent(0.8).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 0), xRadius: 3, yRadius: 3).fill()
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return [] }
        RadialController.shared.showForDrag(kinds: urls.map(Kind.of), mode: .convert)
        return .copy
    }
    override func mouseDown(with event: NSEvent) {
        let files = HotKey.finderSelection()
        if !files.isEmpty { RadialController.shared.showForClick(files: files) }
    }
}
