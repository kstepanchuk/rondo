import AppKit
import UniformTypeIdentifiers

enum Mode: Int, CaseIterable {
    case convert, tools, actions

    var title: String {
        switch self {
        case .convert: return L("Конвертация", "Convert")
        case .tools: return L("Инструменты", "Tools")
        case .actions: return L("Действия", "Actions")
        }
    }
    var key: String { Settings.key(self).symbol }

    /// The mode for the currently held modifier, if any.
    static func from(_ flags: NSEvent.ModifierFlags) -> Mode? {
        Mode.allCases.first { flags.contains(Settings.key($0).flag) }
    }
}

enum Kind: Hashable {
    case folder, image, raw, video, audio, data, yaml, text, pdf, document, ebook, markdown, spreadsheet, csv, presentation, subtitle, archive, other

    static func of(_ url: URL) -> Kind {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue,
           !NSWorkspace.shared.isFilePackage(atPath: url.path) {
            return .folder
        }
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "pdf": return .pdf
        case "md", "markdown": return .markdown
        case "weba", "opus", "oga": return .audio
        case "dav", "h264", "264", "avc", "h265", "265", "hevc": return .video
        case "livp": return .image
        case "mobi", "azw", "azw3", "fb2": return .ebook
        case "docx", "doc", "rtf", "odt", "txt", "html", "htm", "epub", "pages", "rtfd", "webarchive": return .document
        case "xlsx", "xls", "ods", "numbers": return .spreadsheet
        case "csv", "tsv": return .csv
        case "pptx", "ppt", "odp", "key": return .presentation
        case "srt", "vtt": return .subtitle
        case "json", "jsonl": return .data
        case "yaml", "yml": return .yaml
        case "log", "ini", "cfg", "conf", "nfo", "xml", "lrc", "cue", "m3u", "sub", "ass", "ssa", "tex", "bat", "sh": return .text
        case "zip", "7z", "rar", "tar", "gz", "tgz", "bz2", "xz", "tbz", "txz": return .archive
        default: break
        }
        guard let t = UTType(filenameExtension: ext) else { return .other }
        if t.conforms(to: .rawImage) { return .raw }
        if t.conforms(to: .image) { return .image }
        if t.conforms(to: .movie) || t.conforms(to: .video) { return .video }
        if t.conforms(to: .audio) { return .audio }
        return .other
    }

    /// Kind guessed from a UTI (used for file promises and raw drag data).
    static func of(uti: String) -> Kind {
        guard let t = UTType(uti), let ext = t.preferredFilenameExtension else { return .other }
        return of(URL(fileURLWithPath: "x." + ext))
    }
}

struct Operation {
    let id: String
    let title: String
    let symbol: String
    /// Opens its own window (no progress ring at the drop point while the user edits).
    var interactive = false
    /// A deterministic single-file output may be resumed from the durable queue.
    var durable = false
    /// Receives all dropped files at once; returns the files it produced.
    private let body: ([URL]) throws -> [URL]
    init(id: String, title: String, symbol: String, interactive: Bool = false,
         durable: Bool = false, perform: @escaping ([URL]) throws -> [URL]) {
        self.id = id; self.title = title; self.symbol = symbol
        self.interactive = interactive; self.durable = durable; self.body = perform
    }
    func perform(_ urls: [URL]) throws -> [URL] {
        try OutputPublication.run { try body(urls) }
    }
}

// MARK: - Catalog

enum Catalog {
    static func operations(kinds: [Kind], mode: Mode) -> [Operation] {
        let unique = Array(Set(kinds))
        let count = kinds.count
        guard let first = unique.first else { return [] }

        // Batch-only operations that make one output from many inputs.
        var batch: [Operation] = []
        if count > 1 {
            if mode != .actions, unique.allSatisfy({ $0 == .pdf || $0 == .image || $0 == .raw }) { batch.append(mergePDF) }
            if mode == .tools, unique.allSatisfy({ $0 == .image || $0 == .raw }) { batch.append(collage) }
            if mode == .tools, Tools.ffmpeg != nil, unique == [.video] || unique == [.audio] { batch.append(join) }
            if mode == .tools, count == 2, Set(kinds) == [.image, .audio], Tools.ffmpeg != nil {
                batch.append(pictureAudio)
            }
            if mode == .actions { batch.append(zipAll) }
        }

        // Per-file operations available for every kind in the drop.
        var common = list(first, mode)
        for k in unique.dropFirst() {
            let ids = Set(list(k, mode).map(\.id))
            common = common.filter { ids.contains($0.id) }
        }
        if count > 1 && mode == .actions { common.removeAll { $0.id == "zip" } }
        var all = (batch + common).filter { !Settings.isHidden($0.id) }
        if unique.count == 1, let order = Settings.order(layoutKey(first, mode)) {
            let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
            all = all.enumerated().sorted { (rank[$0.element.id] ?? 1000 + $0.offset) < (rank[$1.element.id] ?? 1000 + $1.offset) }
                .map(\.element)
        } else if unique.count == 1, Prefs.shared.learnOrder {
            // The wheel learns: what you pick most for this kind of file moves to the front.
            let key = layoutKey(first, mode)
            all = all.enumerated().sorted { a, b in
                let ua = Usage.count(key, a.element.id), ub = Usage.count(key, b.element.id)
                return ua != ub ? ua > ub : a.offset < b.offset
            }.map(\.element)
        }
        return all
    }

    /// When concrete files are known, hide content-specific operations that
    /// cannot safely apply to that selection (e.g. UTF-8 on OOXML containers).
    static func operations(files: [URL], mode: Mode) -> [Operation] {
        operations(kinds: files.map(Kind.of), mode: mode).filter {
            $0.id != "utf8" || files.allSatisfy(TextEncoding.supportsPlainText)
        }
    }

    static func layoutKey(_ kind: Kind, _ mode: Mode) -> String { "\(kind).\(mode)" }

    /// Which mode an operation belongs to for these kinds (for usage counting).
    static func mode(of id: String, kinds: [Kind]) -> Mode? {
        Mode.allCases.first { m in operations(kinds: kinds, mode: m).contains { $0.id == id } }
    }

    /// Every operation for a kind/mode, ignoring hidden/order (for the settings editor).
    static func allOperations(_ kind: Kind, _ mode: Mode) -> [Operation] {
        list(kind, mode)
    }

    private static func list(_ kind: Kind, _ mode: Mode) -> [Operation] {
        switch mode {
        case .convert: return convert(kind)
        case .tools:
            // Niche tools go last, past "More".
            let niche: Set<String> = ["live-video", "to-live"]
            let ops = tools(kind) + (kind == .audio ? Presets.manage(.audio) : [])
            return ops.filter { !niche.contains($0.id) } + ops.filter { niche.contains($0.id) }
        case .actions: return actions(kind)
        }
    }

    // MARK: Convert

    private static func convert(_ k: Kind) -> [Operation] {
        let ff = Tools.ffmpeg != nil
        switch k {
        case .ebook:
            return Studio.ebookOps(["EPUB", "PDF", "MOBI", "AZW3", "DOCX", "TXT"])
        case .image:
            return Presets.ops(.image) + [
                image("JPG", .jpeg), image("PNG", .png), image("HEIC", .heic),
            ] + (Tools.cwebp != nil ? [webp] : []) + [
            ] + (Images.canWriteAVIF ? [image("AVIF", UTType("public.avif")!)] : []) + [
                image("TIFF", .tiff), image("GIF", .gif),
                image("PDF", .pdf, symbol: "doc.richtext"),
                single("icons", L("Иконка ICNS+ICO", "Icon ICNS+ICO"), "app.badge", ext: nil, suffix: L(" иконки", " icons")) {
                    try Extras.icons($0, into: $1)
                },
            ]
        case .raw:
            return (Tools.cwebp != nil ? [webp] : []) + [rawConv("JPG", .jpeg), rawConv("HEIC", .heic), rawConv(L("TIFF 16 бит", "TIFF 16-bit"), .tiff, ext: "tiff"),
                    rawConv("PNG", .png)] + (Images.canWriteAVIF ? [rawConv("AVIF", UTType("public.avif")!)] : [])
        case .video:
            guard ff else { return [] }
            return Presets.ops(.video) + [
                single("ff-mp4", "MP4", "film", ext: "mp4") { src, dst in
                    if MediaExtras.cameraInput(src) { try MediaExtras.importVideo(src, to: dst) }
                    else { try Tools.ffmpeg(["-i", src.path, "-c:v", "libx264", "-preset", "medium", "-crf", Settings.videoCRF,
                                             "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "160k", "-movflags", "+faststart", dst.path]) }
                },
                media("MOV", "mov", ["-c:v", "libx264", "-crf", Settings.videoCRF, "-pix_fmt", "yuv420p", "-c:a", "aac"]),
                media("WebM", "webm", ["-c:v", "libvpx-vp9", "-crf", "32", "-b:v", "0", "-c:a", "libopus"]),
                media("GIF", "gif", ["-vf", "fps=12,scale='min(720,iw)':-2:flags=lanczos,split[a][b];[a]palettegen[p];[b][p]paletteuse",
                                     "-loop", "0"], symbol: "photo.stack"),
                media("MP3", "mp3", ["-vn", "-c:a", "libmp3lame", "-q:a", "2"], symbol: "music.note"),
            ] + hapOperations
        case .audio:
            guard ff else { return [] }
            return Presets.ops(.audio) + [
                media("MP3", "mp3", ["-vn", "-c:a", "libmp3lame", "-q:a", "2"], symbol: "music.note"),
                media("WAV", "wav", ["-vn"], symbol: "waveform"),
                media("M4A", "m4a", ["-vn", "-c:a", "aac", "-b:a", "192k"], symbol: "music.note"),
                media("FLAC", "flac", ["-vn", "-c:a", "flac"], symbol: "waveform"),
                media("OGG", "ogg", ["-vn", "-c:a", "libopus", "-b:a", "128k"], symbol: "waveform"),
            ]
        case .pdf:
            // PDF → DOCX via Word is left out: Word shows a modal "convert PDF?" prompt.
            return [
                single("pdf-txt", "TXT", "text.alignleft", ext: "txt") { s, d in
                    try PDF.text(s).write(to: d, atomically: true, encoding: .utf8)
                },
                single("pdf-png", L("PNG (1 стр.)", "PNG (page 1)"), "photo", ext: "png") { s, d in
                    let doc = try PDF.open(s)
                    guard let p = doc.page(at: 0), let img = PDF.render(p, size: PDF.dpiSize(PDF.pageSize(p)))
                    else { throw RondoError(L("Пустой PDF", "Empty PDF")) }
                    try Images.write(img, to: d, type: .png)
                },
            ]
        case .document:
            var ops: [Operation] = []
            if Tools.word || Tools.libreOffice != nil {
                ops.append(word("PDF", "pdf", "format PDF", symbol: "doc.richtext"))
            }
            ops += [textutil("DOCX", "docx"), textutil("RTF", "rtf"), textutil("TXT", "txt"),
                    textutil("HTML", "html"), textutil("ODT", "odt")]
            ops += Studio.ebookOps(["MOBI", "AZW3"])
            if Tools.pandoc != nil { ops += [pandoc("Markdown", "md"), pandoc("EPUB", "epub")] }
            return ops
        case .markdown:
            guard Tools.pandoc != nil else { return [] }
            var ops = [pandoc("DOCX", "docx"), pandoc("HTML", "html"), pandoc("EPUB", "epub")]
            if Tools.word || Tools.libreOffice != nil {
                ops.insert(single("md-pdf", "PDF", "doc.richtext", ext: "pdf") { s, d in
                    let tmp = Paths.temp()
                    defer { try? FileManager.default.removeItem(at: tmp) }
                    let docx = tmp.appendingPathComponent(s.deletingPathExtension().lastPathComponent + ".docx")
                    try Tools.run(Tools.pandoc!, ["--sandbox", s.path, "-o", docx.path])
                    try Office.word(docx, to: d, format: "format PDF")
                }, at: 0)
            }
            return ops
        case .spreadsheet:
            var ops: [Operation] = []
            if Tools.excel || Tools.libreOffice != nil {
                ops = [excel("PDF", "pdf", "PDF file format", symbol: "doc.richtext"),
                       excel("CSV", "csv", "CSV file format"),
                       excel("XLSX", "xlsx", "Excel XML file format")]
            } else {
                ops.append(dataConv("csv", only: "xlsx"))
            }
            return ops + [dataConv("json", only: "xlsx"), dataConv("yaml", only: "xlsx")]
        case .csv:
            var ops = [dataConv("json"), dataConv("yaml")]
            if Tools.excel || Tools.libreOffice != nil {
                ops = [excel("XLSX", "xlsx", "Excel XML file format"), excel("PDF", "pdf", "PDF file format", symbol: "doc.richtext")] + ops
            } else {
                ops.insert(dataConv("xlsx"), at: 0)
            }
            return ops
        case .presentation:
            guard Tools.powerPoint || Tools.keynote || Tools.libreOffice != nil else { return [] }
            return [single("ppt-pdf", "PDF", "doc.richtext", ext: "pdf") { s, d in
                try Office.presentationToPDF(s, to: d)
            }]
        case .subtitle:
            return [
                single("vtt", "VTT", "captions.bubble", ext: "vtt") { s, d in
                    if s.pathExtension.lowercased() == "vtt" { try FileManager.default.copyItem(at: s, to: d) }
                    else { try Subtitles.srtToVtt(s, to: d) }
                },
                single("srt", "SRT", "captions.bubble", ext: "srt") { s, d in
                    if s.pathExtension.lowercased() == "srt" { try FileManager.default.copyItem(at: s, to: d) }
                    else { try Subtitles.vttToSrt(s, to: d) }
                },
            ]
        case .data:
            return ["yaml", "csv", "xlsx"].map { dataConv($0) }
        case .yaml:
            return ["json", "csv", "xlsx"].map { dataConv($0) }
        case .archive, .other, .folder, .text:
            return []
        }
    }

    // MARK: Tools

    private static func tools(_ k: Kind) -> [Operation] {
        let ff = Tools.ffmpeg != nil
        switch k {
        case .image:
            var ops = [
                Studio.edit, Studio.mosaic, Studio.liveToVideo, photoCrop, square,
                single("img-half", L("Уменьшить ×0.5", "Shrink ×0.5"), "arrow.down.right.and.arrow.up.left", suffix: L(" уменьш", " small")) {
                    try Images.halve($0, to: $1)
                },
                single("img-rot", L("Повернуть 90°", "Rotate 90°"), "rotate.right", suffix: L(" поворот", " rotated")) {
                    try Images.rotate($0, to: $1)
                },
                single("img-flip", L("Отразить", "Flip"), "arrow.left.and.right.righttriangle.left.righttriangle.right", suffix: L(" отраж", " flipped")) {
                    try Images.flip($0, to: $1)
                },
                single("img-exif", L("Без EXIF и GPS", "Strip EXIF/GPS"), "location.slash", suffix: L(" чистое", " clean")) {
                    try Images.stripMetadata($0, to: $1)
                },
                ocr,
                single("web", L("Для веба", "Web-ready"), "globe", ext: "jpg", suffix: " web") { try Extras.webPhoto($0, to: $1) },
                qr,
                fitImage(1), fitImage(5), fitImage(8), fitImage(25),
                single("palette", L("Палитра", "Palette"), "paintpalette", ext: "png", suffix: L(" палитра", " palette")) {
                    try Extras.palette($0, to: $1)
                },
                Operation(id: "as-icon", title: L("Иконкой для папки…", "As a folder icon…"), symbol: "folder.badge.gearshape",
                          interactive: true) { urls in
                    guard let src = urls.first, let img = NSImage(contentsOf: src) else { return [] }
                    let targets = CustomIcon.pickTargets()
                    try CustomIcon.set(img, on: targets)
                    return []
                },
            ]
            if #available(macOS 14.0, *) {
                ops.insert(single("img-bg", L("Убрать фон", "Remove background"), "person.crop.rectangle", ext: "png",
                                  suffix: L(" без фона", " cutout")) { try Images.removeBackground($0, to: $1) }, at: 0)
            }
            return ops + Presets.manage(.image)
        case .video:
            var ops: [Operation] = [Studio.videoToLive] + Presets.manage(.video)
            if ff {
                ops.append(editOp(video: true))
                if MediaExtras.hdrAvailable {
                    ops.append(single("hdr-sdr", "HDR → SDR", "sun.max", ext: "mp4", suffix: " SDR") {
                        try MediaExtras.hdrToSDR($0, to: $1)
                    })
                }
                ops += [fitVideo(8), fitVideo(25), remux,
                        media("720p", nil, ["-vf", "scale=-2:'min(720,ih)'", "-c:v", "libx264", "-crf", "23", "-preset", "medium",
                                            "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "128k", "-movflags", "+faststart"],
                              symbol: "rectangle.compress.vertical", id: "v-720", ext: "mp4", suffix: " 720p"),
                        media(L("Повернуть 90°", "Rotate 90°"), nil, ["-vf", "transpose=1", "-c:v", "libx264", "-crf", "20",
                                                                      "-pix_fmt", "yuv420p", "-c:a", "copy"],
                              symbol: "rotate.right", id: "v-rot", ext: "mp4", suffix: L(" поворот", " rotated")),
                        media(L("Ускорить ×2", "Speed ×2"), nil, ["-filter_complex", "[0:v]setpts=0.5*PTS[v];[0:a]atempo=2.0[a]",
                                                                  "-map", "[v]", "-map", "[a]?", "-c:v", "libx264", "-crf", "21",
                                                                  "-pix_fmt", "yuv420p", "-c:a", "aac"],
                              symbol: "forward", id: "v-fast", ext: "mp4", suffix: " ×2")]
                ops += [
                    media(L("Сжать", "Compress"), nil, ["-c:v", "libx264", "-preset", "slow", "-crf", "28", "-pix_fmt", "yuv420p",
                                                        "-c:a", "aac", "-b:a", "128k", "-movflags", "+faststart"],
                          symbol: "arrow.down.circle", id: "v-small", ext: "mp4", suffix: L(" сжатое", " small")),
                    media(L("Без звука", "Mute"), nil, ["-c", "copy", "-an"], symbol: "speaker.slash",
                          id: "v-mute", suffix: L(" без звука", " muted")),
                    media(L("Первый кадр", "First frame"), "png", ["-frames:v", "1"], symbol: "photo", id: "v-frame"),
                    single("v-subs", L("Субтитры → SRT", "Subtitles → SRT"), "captions.bubble", ext: "srt") { s, d in
                        do { try Tools.ffmpeg(["-i", s.path, "-map", "0:s:0", d.path]) }
                        catch { throw RondoError(L("В видео нет субтитров", "No subtitle track in video")) }
                    },
                ]
                ops.append(media(L("Вертикаль 9:16", "Vertical 9:16"), nil,
                                 ["-vf", "crop='min(iw,ih*9/16)':'min(ih,iw*16/9)',scale=1080:1920,setsar=1",
                                  "-c:v", "libx264", "-crf", "21", "-pix_fmt", "yuv420p", "-c:a", "aac"],
                                 symbol: "rectangle.portrait", id: "v-vertical", ext: "mp4", suffix: " 9x16"))
            }
            ops.append(transcribe)
            return ops
        case .audio:
            var ops: [Operation] = []
            if ff {
                ops.append(editOp(video: false))
                ops.append(Operation(id: "tags", title: L("Теги и обложка…", "Tags & cover…"), symbol: "music.note.list",
                                     interactive: true) { urls in
                    guard let first = urls.first, let edit = AudioTags.edit(first) else { return [] }
                    // The same tags and cover go to every selected track (handy for a whole album).
                    return try urls.map { s in
                        let d = try Paths.out(for: s, ext: s.pathExtension, suffix: L(" теги", " tagged"))
                        try AudioTags.write(s, tags: edit.tags, cover: edit.cover, to: d)
                        return d
                    }
                })
                ops += [
                    media(L("Моно", "Mono"), nil, ["-ac", "1"], symbol: "speaker.wave.1", id: "a-mono", suffix: L(" моно", " mono")),
                    media(L("Выровнять громкость", "Normalize"), nil, ["-af", "loudnorm=I=-16:TP=-1.5:LRA=11"],
                          symbol: "dial.medium", id: "a-norm", suffix: L(" норм", " norm")),
                    media(L("Убрать тишину", "Trim silence"), nil,
                          ["-af", "silenceremove=start_periods=1:start_threshold=-45dB:stop_periods=-1:stop_duration=0.6:stop_threshold=-45dB"],
                          symbol: "waveform.badge.minus", id: "a-silence", suffix: L(" без тишины", " trimmed")),
                ]
            }
            ops.append(transcribe)
            return ops
        case .raw:
            return [
                photoCrop, square,
                single("raw-preview", L("Быстрое превью", "Quick preview"), "bolt", ext: "jpg", suffix: L(" превью", " preview")) {
                    try Raw.embeddedPreview($0, to: $1)
                },
                single("web", L("Для веба", "Web-ready"), "globe", ext: "jpg", suffix: " web") { try Extras.webPhoto($0, to: $1) },
                fitImage(1), fitImage(5), fitImage(8), fitImage(25),
                Operation(id: "raw-info", title: L("Данные съёмки", "Shot info"), symbol: "camera") { urls in
                    let text = try urls.map { "\($0.lastPathComponent): \(try Raw.shotInfo($0))" }.joined(separator: "\n")
                    DispatchQueue.main.async {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                    return []
                },
                single("palette", L("Палитра", "Palette"), "paintpalette", ext: "png", suffix: L(" палитра", " palette")) {
                    try Extras.palette($0, to: $1)
                },
            ]
        case .pdf:
            return [explodePDF, ocr, qr,
                    single("pdf-split", L("По страницам", "Split pages"), "doc.on.doc", ext: nil, suffix: L(" страницы", " pages")) {
                        try PDF.split($0, into: $1)
                    },
                    single("pdf-small", L("Сжать", "Compress"), "arrow.down.circle", ext: "pdf", suffix: L(" сжатый", " small")) {
                        try PDF.compress($0, to: $1)
                    },
                    single("pdf-rot", L("Повернуть", "Rotate"), "rotate.right", ext: "pdf", suffix: L(" поворот", " rotated")) {
                        try PDFTools.rotate($0, to: $1)
                    },
                    single("pdf-num", L("Номера страниц", "Page numbers"), "number.square", ext: "pdf", suffix: L(" с номерами", " numbered")) {
                        try PDFTools.number($0, to: $1)
                    },
                    pdfPages(keep: true), pdfPages(keep: false), pdfWatermark]
        case .presentation:
            guard Tools.powerPoint || Tools.keynote || Tools.libreOffice != nil else { return [] }
            return [explodeSlides]
        case .document, .markdown, .csv, .subtitle, .data, .yaml, .text:
            return [toUTF8]
        default:
            return []
        }
    }

    // MARK: Actions

    private static func actions(_ k: Kind) -> [Operation] {
        let zip = single("zip", "ZIP", "doc.zipper", ext: "zip") { s, d in
            try Tools.run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", s.path, d.path])
        }
        let sevenZip: Operation? = Tools.sevenZip.map { sz in
            single("7z", "7Z", "doc.zipper", ext: "7z") { s, d in try Tools.run(sz, ["a", "-bd", d.path, s.path]) }
        }
        let path = Operation(id: "path", title: L("Копировать путь", "Copy path"), symbol: "link") { urls in
            DispatchQueue.main.sync {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
            }
            return []
        }
        let reveal = Operation(id: "reveal", title: L("Показать в Finder", "Reveal in Finder"), symbol: "folder") { urls in
            DispatchQueue.main.async { NSWorkspace.shared.activateFileViewerSelecting(urls) }
            return []
        }
        let airdrop = Operation(id: "airdrop", title: "AirDrop", symbol: "airplayaudio") { urls in
            Extras.airDrop(urls)
            return []
        }
        let phone = Operation(id: "phone", title: L("На телефон", "To phone"), symbol: "qrcode") { urls in
            var failure: Error?
            DispatchQueue.main.sync { do { try PhoneShare.start(urls) } catch { failure = error } }
            if let failure { throw failure }
            return []
        }
        let share = Operation(id: "share", title: L("Поделиться", "Share"), symbol: "square.and.arrow.up") { urls in
            FileActions.share(urls)
            return []
        }
        let shelf = Operation(id: "shelf", title: L("Полочка", "Shelf"), symbol: "tray") { urls in
            DispatchQueue.main.async { ShelfPanel.show(urls) }
            return []
        }
        let move = Operation(id: "move", title: L("Переместить в…", "Move to…"), symbol: "folder.badge.plus") { urls in
            try FileActions.move(urls)
        }
        let terminal = Operation(id: "terminal", title: L("Терминал", "Terminal"), symbol: "terminal") { urls in
            try FileActions.openTerminal(urls)
            return []
        }
        let meta = Operation(id: "meta", title: L("Метаданные", "Metadata"), symbol: "info.circle") { urls in
            Metadata.show(urls)
            return []
        }
        let icon = Operation(id: "icon", title: L("Своя иконка…", "Custom icon…"), symbol: "photo.badge.plus", interactive: true) { urls in
            guard let img = CustomIcon.pickImage() else { return [] }
            try CustomIcon.set(img, on: urls)
            return []
        }
        let iconReset = Operation(id: "icon-reset", title: L("Обычная иконка", "Default icon"), symbol: "arrow.uturn.backward.square") { urls in
            try CustomIcon.set(nil, on: urls)
            return []
        }
        let sha = Operation(id: "sha", title: "SHA-256", symbol: "number") { urls in
            let lines = try urls.map { "\(try Extras.sha256($0))  \($0.lastPathComponent)" }
            DispatchQueue.main.async {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
            }
            return []
        }
        let dup = Operation(id: "dup", title: L("Дубликат", "Duplicate"), symbol: "plus.square.on.square") { urls in
            try urls.map { s in
                let d = try Paths.result(s.deletingLastPathComponent(),
                                     s.deletingPathExtension().lastPathComponent + L(" копия", " copy"),
                                     s.pathExtension)
                try FileManager.default.copyItem(at: s, to: d)
                return d
            }
        }

        // Most used first: the first seven stay on the main ring, the rest go under "More".
        var ops: [Operation] = []
        if k == .archive { ops.append(unpack) }
        if k == .folder { ops.append(arenaDeck) }
        ops += [zip, airdrop, phone, share, shelf, move, path, reveal, terminal, meta]
        if k != .folder { ops.append(sha) }
        ops += [dup, icon, iconReset]
        if let sevenZip { ops.append(sevenZip) }
        return ops + UserShortcuts.operations
    }

    // MARK: Builders

    /// A per-file operation writing to ~/Downloads/Rondo/<name><suffix>.<ext>.
    /// `ext == nil` with a non-default suffix produces a folder; otherwise keeps the source extension.
    private static func single(_ id: String, _ title: String, _ symbol: String,
                               ext: String? = "", suffix: String = "",
                               _ body: @escaping (URL, URL) throws -> Void) -> Operation {
        Operation(id: id, title: title, symbol: symbol, durable: ext != nil && id != "stt") { urls in
            try urls.map { s in
                let e: String? = ext == "" ? s.pathExtension : ext
                let d = try Paths.out(for: s, ext: e, suffix: suffix)
                try body(s, d)
                return d
            }
        }
    }

    private static var hapOperations: [Operation] {
        guard MediaExtras.hapAvailable else { return [] }
        return MediaExtras.HAP.allCases.map { format in
            single(format.id, format.title, "film", ext: "mov", suffix: " " + format.title) {
                try MediaExtras.hap($0, to: $1, format: format)
            }
        }
    }

    private static let pictureAudio = Operation(id: "picture-audio-video",
        title: L("Картинка + звук → видео", "Picture + audio → video"), symbol: "film") { urls in
        guard urls.count == 2, let picture = urls.first(where: { Kind.of($0) == .image }),
              let audio = urls.first(where: { Kind.of($0) == .audio }) else {
            throw RondoError(L("Выберите одну картинку и один аудиофайл", "Choose one image and one audio file"))
        }
        let dest = try Paths.out(for: audio, ext: "mp4", suffix: " video")
        try MediaExtras.pictureAudio(picture, audio: audio, to: dest)
        return [dest]
    }

    private static func fitImage(_ mb: Int) -> Operation {
        single("fit-\(mb)", L("До \(mb) МБ", "Under \(mb) MB"), "arrow.down.right.and.arrow.up.left.circle",
               ext: "jpg", suffix: L(" до \(mb) МБ", " \(mb)MB")) { try Extras.fitImage($0, to: $1, maxBytes: mb * 1_000_000) }
    }

    private static func fitVideo(_ mb: Int) -> Operation {
        single("vfit-\(mb)", L("До \(mb) МБ", "Under \(mb) MB"), "arrow.down.right.and.arrow.up.left.circle",
               ext: "mp4", suffix: L(" до \(mb) МБ", " \(mb)MB")) { try Extras.fitVideo($0, to: $1, maxBytes: mb * 1_000_000) }
    }

    /// WebP through cwebp. Anything ImageIO can read (HEIC, RAW…) goes through a temporary PNG first.
    private static let webp = single("webp", "WebP", "photo", ext: "webp") { s, d in
        guard let cwebp = Tools.cwebp else { throw RondoError(L("Нужен cwebp: brew install webp", "cwebp required: brew install webp")) }
        let tmp = Paths.temp()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let png = tmp.appendingPathComponent("in.png")
        try Images.write(try PhotoCrop.upright(s), to: png, type: .png)
        try Tools.run(cwebp, ["-quiet", "-q", "\(Int(Settings.imageQuality * 100))", "-metadata", "icc", png.path, "-o", d.path])
    }

    /// Keep or delete pages; asks which (e.g. "1-3, 5").
    private static func pdfPages(keep: Bool) -> Operation {
        Operation(id: keep ? "pdf-pages" : "pdf-delete",
                  title: keep ? L("Оставить страницы…", "Keep pages…") : L("Удалить страницы…", "Delete pages…"),
                  symbol: keep ? "doc.on.doc" : "doc.badge.ellipsis", interactive: true) { urls in
            guard let pages = Ask.text(keep ? L("Какие страницы оставить?", "Which pages to keep?")
                                            : L("Какие страницы удалить?", "Which pages to delete?"),
                                       L("Номера через запятую, диапазоны через дефис.", "Numbers separated by commas, ranges with a dash."),
                                       placeholder: "1-3, 5") else { return [] }
            return try urls.map { s in
                let d = try Paths.out(for: s, ext: "pdf", suffix: keep ? L(" страницы ", " pages ") + pages : L(" без ", " without ") + pages)
                try PDFTools.select(s, pages: pages, keep: keep, to: d)
                return d
            }
        }
    }

    private static let pdfWatermark = Operation(id: "pdf-mark", title: L("Водяной знак…", "Watermark…"),
                                                symbol: "seal", interactive: true) { urls in
        guard let text = Ask.text(L("Текст водяного знака", "Watermark text"), "",
                                  placeholder: L("ЧЕРНОВИК", "DRAFT")) else { return [] }
        return try urls.map { s in
            let d = try Paths.out(for: s, ext: "pdf", suffix: L(" со знаком", " watermarked"))
            try PDFTools.watermark(s, text: text, to: d)
            return d
        }
    }

    /// Several clips or tracks → one file, in name order. Same codecs are joined without
    /// re-encoding; otherwise everything is re-encoded to the first clip's size.
    private static let join = Operation(id: "join", title: L("Склеить", "Join"), symbol: "film.stack") { urls in
        let files = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard let first = files.first, files.count > 1 else { throw RondoError(L("Нужно хотя бы два файла", "Needs at least two files")) }
        let video = Kind.of(first) == .video
        let ext = video ? "mp4" : first.pathExtension.lowercased()
        let d = try Paths.result(Paths.dir(for: first), L("Склейка", "Joined"), ext)
        let tmp = Paths.temp()
        defer { try? FileManager.default.removeItem(at: tmp) }

        // 1) Fast path: concat demuxer, stream copy — only when every file has the same streams.
        func signature(_ f: URL) -> String? {
            guard let ffprobe = Tools.find("ffprobe") else { return nil }
            return try? Tools.run(ffprobe, ["-v", "error", "-show_entries",
                                            "stream=codec_type,codec_name,width,height,pix_fmt,sample_rate,channels",
                                            "-of", "csv=p=0", f.path])
        }
        let signatures = files.map(signature)
        let sameStreams = signatures.allSatisfy { $0 != nil && $0 == signatures[0] }
        let list = tmp.appendingPathComponent("list.txt")
        try files.map { "file '\($0.path.replacingOccurrences(of: "'", with: "'\\''"))'" }
            .joined(separator: "\n").write(to: list, atomically: true, encoding: .utf8)
        if sameStreams, (try? Tools.ffmpeg(["-f", "concat", "-safe", "0", "-protocol_whitelist", "file,pipe",
                               "-i", list.path, "-c", "copy", "-movflags", "+faststart", d.path])) != nil {
            return [d]
        }
        try? FileManager.default.removeItem(at: d)

        // 2) Re-encode with the concat filter.
        var args: [String] = []
        for f in files { args += ["-i", f.path] }
        var graph = "", inputs = ""
        if video {
            guard let ffprobe = Tools.find("ffprobe") else { throw RondoError("ffprobe") }
            let wh = try Tools.run(ffprobe, ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height",
                                             "-of", "csv=p=0", first.path]).trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: ",").compactMap { Int($0) }
            let (w, h) = wh.count == 2 ? (wh[0] / 2 * 2, wh[1] / 2 * 2) : (1280, 720)
            for i in files.indices {
                graph += "[\(i):v]scale=\(w):\(h):force_original_aspect_ratio=decrease,pad=\(w):\(h):(ow-iw)/2:(oh-ih)/2,setsar=1,fps=30[v\(i)];"
                graph += "[\(i):a]aresample=48000,aformat=channel_layouts=stereo[a\(i)];"
                inputs += "[v\(i)][a\(i)]"
            }
            graph += "\(inputs)concat=n=\(files.count):v=1:a=1[v][a]"
            args += ["-filter_complex", graph, "-map", "[v]", "-map", "[a]", "-c:v", "libx264", "-crf", "20",
                     "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", d.path]
        } else {
            for i in files.indices { inputs += "[\(i):a]" }
            graph = "\(inputs)concat=n=\(files.count):v=0:a=1[a]"
            args += ["-filter_complex", graph, "-map", "[a]", d.path]
        }
        do { try Tools.ffmpeg(args) } catch {
            throw RondoError(L("Не удалось склеить: у одного из роликов, возможно, нет звука", "Couldn't join: one clip may have no audio"))
        }
        return [d]
    }

    /// MOV ⇄ MP4 (and MKV/M4V → MP4) by copying the streams: seconds, no quality loss.
    private static let remux = Operation(id: "remux", title: L("Перепаковать", "Rewrap"), symbol: "shippingbox.and.arrow.backward") { urls in
        try urls.map { s in
            let target = ["mp4", "m4v"].contains(s.pathExtension.lowercased()) ? "mov" : "mp4"
            let d = try Paths.out(for: s, ext: target)
            do {
                try Tools.ffmpeg(["-i", s.path, "-map", "0:v?", "-map", "0:a?", "-c", "copy", "-movflags", "+faststart", d.path])
            } catch {
                try? FileManager.default.removeItem(at: d)
                throw RondoError(L("Кодеки не подходят для .\(target) без перекодирования — используйте конвертацию",
                                   "These codecs can't go into .\(target) without re-encoding; use Convert instead"))
            }
            return d
        }
    }

    /// Operations whose point is a smaller file: the toast shows the savings.
    static let shrinking: Set<String> = ["web", "v-small", "pdf-small", "img-half", "img-exif",
                                         "fit-1", "fit-5", "fit-8", "fit-25", "vfit-8", "vfit-25"]

    /// "Trim…" (audio/video) / "Trim & crop…" (video): opens the editor for the first file.
    private static func editOp(video: Bool) -> Operation {
        Operation(id: video ? "v-edit" : "a-edit",
                  title: video ? L("Обрезать и кроп…", "Trim & crop…") : L("Обрезать…", "Trim…"),
                  symbol: video ? "crop" : "scissors", interactive: true) { urls in
            guard let s = urls.first, let r = Editor.edit(s, isVideo: video) else { return [] }
            let d = try Paths.out(for: s, ext: video ? "mp4" : s.pathExtension, suffix: L(" обрезка", " trimmed"))
            try Editor.export(s, r, to: d, isVideo: video)
            return [d]
        }
    }

    private static let square = Operation(id: "square", title: L("Квадрат", "Square"), symbol: "square") { urls in
        try urls.map { s in
            let img = try PhotoCrop.upright(s)
            let r = PhotoCrop.centred(1, in: CGSize(width: img.width, height: img.height))
            let d = try Paths.out(for: s, ext: PhotoCrop.outputExt(s), suffix: L(" квадрат", " square"))
            try PhotoCrop.crop(s, normalized: r, to: d)
            return d
        }
    }

    /// Editor for the first photo; the same frame is applied to all of them.
    private static let photoCrop = Operation(id: "crop", title: L("Кроп…", "Crop…"), symbol: "crop", interactive: true) { urls in
        guard let first = urls.first, let rect = PhotoCrop.edit(first) else { return [] }
        return try urls.map { s in
            let d = try Paths.out(for: s, ext: PhotoCrop.outputExt(s), suffix: L(" кроп", " crop"))
            try PhotoCrop.crop(s, normalized: rect, to: d)
            return d
        }
    }

    /// JSON / YAML / CSV / XLSX conversion without Office. `only` limits it to one source extension.
    private static func dataConv(_ ext: String, only: String? = nil) -> Operation {
        let title = ["json": "JSON", "yaml": "YAML", "csv": "CSV", "xlsx": "XLSX"][ext] ?? ext.uppercased()
        return single("d-\(ext)", title, ext == "xlsx" || ext == "csv" ? "tablecells" : "curlybraces", ext: ext) { s, d in
            let se = s.pathExtension.lowercased()
            if let only, se != only { throw RondoError(L("Только для .\(only)", "Only for .\(only)")) }
            if se == ext || (ext == "yaml" && se == "yml") {
                throw RondoError(L("Файл уже в \(title)", "Already \(title)"))
            }
            try DataConvert.convert(s, to: d)
        }
    }

    private static let toUTF8 = Operation(id: "utf8", title: L("В UTF-8", "To UTF-8"), symbol: "character.textbox", durable: true) { urls in
        // A file that is already UTF-8 isn't an error: nothing to do, say so.
        let notify = !CLI.isInvocation(CommandLine.arguments) && !CommandLine.arguments.contains("--self-test")
        return try urls.compactMap { s in
            try TextEncoding.requirePlainText(s)
            if TextEncoding.isUTF8(s) {
                if notify { DispatchQueue.main.async { Toast.show("UTF-8", sub: L("«\(s.lastPathComponent)» уже в UTF-8", "“\(s.lastPathComponent)” is already UTF-8")) } }
                return nil
            }
            let d = try Paths.out(for: s, ext: s.pathExtension, suffix: " (UTF-8)")
            let from = try TextEncoding.toUTF8(s, to: d)
            if notify { DispatchQueue.main.async { Toast.show("UTF-8", sub: L("Было: \(from)", "Was: \(from)")) } }
            return d
        }
    }

    private static func rawConv(_ title: String, _ type: UTType, ext: String? = nil) -> Operation {
        single("raw-" + (ext ?? title.lowercased()), title, "camera.aperture", ext: ext ?? title.lowercased()) { s, d in
            try Raw.convert(s, to: d, type: type)
        }
    }

    private static func image(_ title: String, _ type: UTType, symbol: String = "photo") -> Operation {
        single("img-" + title, title, symbol, ext: title.lowercased()) { s, d in
            try Images.convert(s, to: d, type: type)
        }
    }

    private static func media(_ title: String, _ ext: String?, _ args: [String], symbol: String = "film",
                              id: String? = nil, ext forced: String? = nil, suffix: String = "") -> Operation {
        single(id ?? "ff-" + (ext ?? title), title, symbol, ext: forced ?? ext ?? "", suffix: suffix) { s, d in
            try Tools.ffmpeg(["-i", s.path] + args + [d.path])
        }
    }

    private static func textutil(_ title: String, _ ext: String) -> Operation {
        single("tu-" + ext, title, "doc.text", ext: ext) { s, d in
            if s.pathExtension.lowercased() == ext { try FileManager.default.copyItem(at: s, to: d); return }
            try Tools.run("/usr/bin/textutil", ["-convert", ext, "-output", d.path, s.path])
        }
    }

    private static func pandoc(_ title: String, _ ext: String) -> Operation {
        single("pd-" + ext, title, "doc.text", ext: ext) { s, d in
            try Tools.run(Tools.pandoc!, ["--sandbox", s.path, "-o", d.path])
        }
    }

    private static func word(_ title: String, _ ext: String, _ format: String, symbol: String = "doc.text") -> Operation {
        single("w-" + ext, title, symbol, ext: ext) { s, d in try Office.word(s, to: d, format: format) }
    }

    private static func excel(_ title: String, _ ext: String, _ format: String, symbol: String = "tablecells") -> Operation {
        single("x-" + ext, title, symbol, ext: ext) { s, d in try Office.excel(s, to: d, format: format) }
    }

    private static let ocr = single("ocr", L("Текст (OCR)", "Text (OCR)"), "text.viewfinder", ext: "txt", suffix: " OCR") { s, d in
        let text = try OCR.text(of: s)
        try text.write(to: d, atomically: true, encoding: .utf8)
        DispatchQueue.main.async {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    private static let qr = Operation(id: "qr", title: L("QR → текст", "Read QR"), symbol: "qrcode.viewfinder") { urls in
        _ = try urls.flatMap(Extras.barcodes)
        return []
    }

    private static let collage = Operation(id: "collage", title: L("Коллаж", "Collage"), symbol: "square.grid.3x2") { urls in
        let d = try Paths.result(Paths.dir(for: urls.first), L("Коллаж", "Collage"), "png")
        try Extras.collage(urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }, to: d)
        return [d]
    }

    private static let transcribe = single("stt", L("Расшифровать", "Transcribe"), "text.bubble", ext: "txt") { s, d in
        try Transcriber.transcribe(s).write(to: d, atomically: true, encoding: .utf8)
    }

    /// Folder next to the source named like the file.
    private static func folderNextTo(_ s: URL) throws -> URL {
        try Paths.result(s.deletingLastPathComponent(), s.deletingPathExtension().lastPathComponent, nil)
    }

    private static let explodePDF = Operation(id: "explode", title: L("Разложить в PNG", "Explode to PNG"),
                                              symbol: "square.grid.2x2") { urls in
        try urls.map { s in
            let dir = try folderNextTo(s)
            try PDF.explode(PDF.open(s), into: dir) { PDF.dpiSize($0) }
            return dir
        }
    }

    private static let explodeSlides = Operation(id: "explode", title: L("Разложить в PNG", "Explode to PNG"),
                                                 symbol: "square.grid.2x2") { urls in
        try urls.map { s in
            let tmp = Paths.temp()
            defer { try? FileManager.default.removeItem(at: tmp) }
            let pdf = tmp.appendingPathComponent("slides.pdf")
            try Office.presentationToPDF(s, to: pdf)
            let dir = try folderNextTo(s)
            try PDF.explode(PDF.open(pdf), into: dir) { PDF.slideSize($0) }
            return dir
        }
    }

    private static let arenaDeck = Operation(id: "arena-deck", title: L("В Arena как деку", "Arena deck"),
                                             symbol: "square.stack.3d.down.right") { urls in
        let names = try urls.map { folder -> String in
            try Arena.addDeck(from: folder)
            return "«\(folder.lastPathComponent)» (\(Arena.slides(in: folder).count))"
        }
        DispatchQueue.main.async {
            Toast.show(L("Добавлено в Arena", "Added to Arena"), sub: names.joined(separator: ", "))
        }
        return []
    }

    private static let unpack = Operation(id: "unpack", title: L("Распаковать", "Extract"), symbol: "shippingbox") { urls in
        try urls.map { s in
            let dir = try Paths.result(Paths.dir(for: s), s.deletingPathExtension().lastPathComponent, nil)
            try ArchiveSafety.extract(s, to: dir)
            return dir
        }
    }

    private static let mergePDF = Operation(id: "merge", title: L("Объединить в PDF", "Merge to PDF"),
                                            symbol: "rectangle.stack") { urls in
        let sorted = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let d = try Paths.result(Paths.dir(for: urls.first), L("Объединённый", "Merged"), "pdf")
        try PDF.merge(sorted, to: d)
        return [d]
    }

    private static let zipAll = Operation(id: "zip-all", title: L("ZIP всех", "ZIP all"), symbol: "doc.zipper") { urls in
        let tmp = Paths.temp()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let name = L("Архив", "Archive")
        let folder = tmp.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for u in urls {
            try FileManager.default.copyItem(at: u, to: Paths.unique(folder, u.deletingPathExtension().lastPathComponent, u.pathExtension))
        }
        let d = try Paths.result(Paths.dir(for: urls.first), name, "zip")
        try Tools.run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", folder.path, d.path])
        return [d]
    }
}
