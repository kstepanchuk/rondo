import AppKit

/// Local camera import and optional HAP/HDR codecs, independently of the
/// ordinary FFmpeg engine. Missing optional capabilities never disable it.
enum MediaExtras {
    struct Stream: Decodable {
        let width: Int?, height: Int?
        let color_transfer: String?, color_primaries: String?, color_space: String?, color_range: String?
    }
    private struct Probe: Decodable { let streams: [Stream] }
    private struct Capabilities {
        let exe: String
        let encoders: Set<String>
        let filters: Set<String>
    }
    private static let capabilities: [Capabilities] = {
        var result: [Capabilities] = []
        for exe in [Tools.find("ffmpeg-media"), Tools.ffmpeg].compactMap({$0}) where !result.contains(where: {$0.exe == exe}) {
            guard let enc = try? Tools.run(exe, ["-hide_banner", "-encoders"]),
                  let filt = try? Tools.run(exe, ["-hide_banner", "-filters"]) else { continue }
            func names(_ output: String) -> Set<String> {
                Set(output.split(separator: "\n").compactMap { line in
                    let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                    return cols.count >= 2 ? String(cols[1]) : nil
                })
            }
            result.append(Capabilities(exe: exe, encoders: names(enc), filters: names(filt)))
        }
        return result
    }()
    static var hapAvailable: Bool { capabilities.contains { $0.encoders.contains("hap") } }
    static var hdrAvailable: Bool { hdrEngine != nil }
    private static var hdrEngine: String? {
        capabilities.first {$0.encoders.contains("libx264") && $0.filters.contains("zscale") && $0.filters.contains("tonemap")}?.exe
    }
    private static let rawFormats = ["h264": "h264", "264": "h264", "avc": "h264", "h265": "hevc", "265": "hevc", "hevc": "hevc"]
    static func isRaw(_ src: URL) -> Bool { rawFormats[src.pathExtension.lowercased()] != nil }
    static func cameraInput(_ src: URL) -> Bool { isRaw(src) || src.pathExtension.lowercased() == "dav" }
    private static func inputOptions(_ src: URL, fps: Double? = nil) -> [String] {
        let ext = src.pathExtension.lowercased()
        if let raw = rawFormats[ext] {
            var args = ["-f", raw]
            if let fps { args += ["-framerate", String(fps)] }
            return args
        }
        return ext == "dav" ? ["-f", "dhav"] : []
    }
    private static func probe(_ src: URL, fps: Double? = nil) throws -> Stream {
        guard let ffprobe = Tools.find("ffprobe") else { throw RondoError("ffprobe required") }
        let text = try Tools.run(ffprobe, ["-v", "error", "-protocol_whitelist", "file,pipe"] + inputOptions(src, fps: fps) + [
            "-select_streams", "v:0", "-show_entries",
            "stream=width,height,color_transfer,color_primaries,color_space,color_range", "-of", "json", src.path
        ])
        guard let info = try JSONDecoder().decode(Probe.self, from: Data(text.utf8)).streams.first,
              let w = info.width, let h = info.height, w > 0, h > 0,
              w <= 16384, h <= 16384, w * h <= 100_000_000 else {
            throw RondoError(L("Нет пригодного видеопотока", "No usable video stream"))
        }
        return info
    }
    private static func run(_ exe: String, _ args: [String], to dest: URL) throws {
        // Publish only a complete output. Keep the extension for muxer selection.
        let temp = dest.deletingLastPathComponent().appendingPathComponent(".rondo-media-" + UUID().uuidString + "." + dest.pathExtension)
        defer { try? FileManager.default.removeItem(at: temp) }
        try Tools.run(exe, ["-hide_banner", "-loglevel", "error", "-nostdin", "-y",
                           "-protocol_whitelist", "file,pipe"] + args + [temp.path])
        guard (try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0 else {
            throw RondoError(L("Пустой видеофайл", "Empty video output"))
        }
        try FileManager.default.moveItem(at: temp, to: dest)
    }

    /// Raw input FPS: FFmpeg reads stream timing where available, otherwise
    /// uses its demuxer fallback (normally 25 fps); CLI accepts an override.
    static func importVideo(_ src: URL, to dest: URL, fps: Double? = nil) throws {
        guard cameraInput(src) else { throw RondoError(L("Ожидается DAV, H.264 или H.265", "Expected DAV, H.264 or H.265")) }
        if let fps {
            guard isRaw(src), fps.isFinite, (1...240).contains(fps) else {
                throw RondoError(L("FPS 1–240 можно задать только для сырого видеопотока", "FPS 1–240 only applies to raw video"))
            }
        }
        _ = try probe(src, fps: fps)
        guard let exe = Tools.ffmpeg else { throw RondoError("ffmpeg required") }
        try run(exe, ["-fflags", "+genpts"] + (fps.map { ["-r", String($0)] } ?? []) + inputOptions(src) + ["-i", src.path,
            "-map", "0:v:0", "-map", "0:a:0?", "-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2:0:0",
            "-c:v", "libx264", "-crf", Settings.videoCRF, "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "160k", "-movflags", "+faststart"], to: dest)
    }

    enum HAP: String, CaseIterable {
        case hap, hapAlpha = "hap_alpha", hapQ = "hap_q"
        var id: String { switch self { case .hap: return "hap"; case .hapAlpha: return "hap-alpha"; case .hapQ: return "hap-q" } }
        var title: String { switch self { case .hap: return "HAP"; case .hapAlpha: return "HAP Alpha"; case .hapQ: return "HAP Q" } }
    }
    static func hap(_ src: URL, to dest: URL, format: HAP) throws {
        guard let exe = capabilities.first(where: {$0.encoders.contains("hap")})?.exe else {
            throw RondoError(L("Нужен FFmpeg с кодеком HAP", "FFmpeg with HAP encoder required"))
        }
        _ = try probe(src)
        let padColor = format == .hapAlpha ? "black@0" : "black"
        // HAP requires multiples of four; pad without resampling the content.
        try run(exe, inputOptions(src) + ["-i", src.path, "-map", "0:v:0", "-map", "0:a:0?",
            "-vf", "format=rgba,pad=ceil(iw/4)*4:ceil(ih/4)*4:0:0:color=\(padColor)",
            "-c:v", "hap", "-format", format.rawValue, "-chunks", "1",
            "-c:a", "pcm_s16le"], to: dest)
    }

    static func hdrToSDR(_ src: URL, to dest: URL) throws {
        guard let exe = hdrEngine else { throw RondoError(L("Нужен FFmpeg с zscale и tonemap", "FFmpeg with zscale and tonemap required")) }
        let v = try probe(src)
        guard let transfer = v.color_transfer, ["smpte2084", "arib-std-b67"].contains(transfer),
              let primaries = v.color_primaries, ["bt2020", "smpte432", "bt709"].contains(primaries),
              let space = v.color_space, ["bt2020nc", "bt2020c", "bt709"].contains(space),
              let range = v.color_range, ["tv", "pc"].contains(range) else {
            throw RondoError(L("Не определены корректные HDR-метаданные PQ/HLG; исходник не изменён",
                               "Valid PQ/HLG HDR colour metadata is missing; source unchanged"))
        }
        // Transfer to linear light first; apply Hable mapping, then encode SDR.
        let filter = "zscale=t=linear:npl=100,format=gbrpf32le,zscale=p=bt709,tonemap=tonemap=hable:desat=2,zscale=t=bt709:m=bt709:r=tv,format=yuv420p,pad=ceil(iw/2)*2:ceil(ih/2)*2:0:0"
        try run(exe, inputOptions(src) + ["-i", src.path, "-map", "0:v:0", "-map", "0:a:0?", "-vf", filter,
            "-c:v", "libx264", "-crf", Settings.videoCRF, "-pix_fmt", "yuv420p",
            "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709", "-color_range", "tv",
            "-c:a", "aac", "-b:a", "160k", "-movflags", "+faststart"], to: dest)
    }

    static func pictureAudio(_ picture: URL, audio: URL, to dest: URL) throws {
        guard Kind.of(picture) == .image, Kind.of(audio) == .audio,
              let exe = Tools.ffmpeg else { throw RondoError(L("Нужна одна картинка и один аудиофайл", "Choose one image and one audio file")) }
        let dir = Paths.temp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = dir.appendingPathComponent("picture.png")
        try Images.write(try PhotoCrop.upright(picture), to: png, type: .png)
        try run(exe, ["-loop", "1", "-framerate", "30", "-i", png.path, "-i", audio.path,
            "-map", "0:v:0", "-map", "1:a:0", "-vf",
            "scale=w='min(1920,iw)':h='min(1080,ih)':force_original_aspect_ratio=decrease,pad=ceil(iw/2)*2:ceil(ih/2)*2:0:0,setsar=1,format=yuv420p",
            "-c:v", "libx264", "-tune", "stillimage", "-crf", Settings.videoCRF,
            "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "192k", "-shortest", "-movflags", "+faststart"], to: dest)
    }
}
