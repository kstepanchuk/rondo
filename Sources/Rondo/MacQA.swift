import AppKit
import PDFKit

/// Explicit fixture-only/offscreen hooks; no clipboard, no global event taps,
/// no notifications, no settings mutation, no network/third-party apps.
enum MacQA {
    static func catalog() throws {
        let kinds: [Kind] = [.folder,.image,.raw,.video,.audio,.data,.yaml,.text,.pdf,.document,.ebook,.markdown,.spreadsheet,.csv,.presentation,.subtitle,.archive,.other]
        var rows: [[String:Any]] = []
        func append(_ key: String, _ kinds: [Kind]) {
            for mode in Mode.allCases {
                for op in Catalog.operations(kinds: kinds, mode: mode) {
                    rows.append(["fixture":key,"category":mode.title,"id":op.id,"title":op.title,
                                 "interactive":op.interactive,"durable":op.durable])
                }
            }
        }
        for kind in kinds { append(String(describing:kind),[kind]) }
        append("batch-image", [.image,.image]); append("batch-pdf",[.pdf,.image])
        append("batch-video",[.video,.video]); append("batch-audio",[.audio,.audio])
        append("batch-mixed",[.image,.audio])
        print(String(decoding: try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted,.sortedKeys]), as: UTF8.self))
    }

    static func core(_ id: String, root: URL) throws {
        let i = root.appendingPathComponent("fixtures", isDirectory: true)
        let o = root.appendingPathComponent("core-output", isDirectory: true)
        try FileManager.default.createDirectory(at: o, withIntermediateDirectories: true)
        Paths.overrideOutput = o
        defer { Paths.overrideOutput = nil }
        let img = i.appendingPathComponent("photo.png")
        let vid = i.appendingPathComponent("video.mp4")
        let audio = i.appendingPathComponent("voice.wav")
        let pdf = i.appendingPathComponent("scan.pdf")
        func out(_ name: String) -> URL { o.appendingPathComponent(name) }
        func ensure(_ condition: Bool, _ why: String) throws { if !condition { throw RondoError(why) } }
        switch id {
        case "ocr-image", "ocr-pdf":
            let text = try OCR.text(of: id == "ocr-image" ? img : pdf)
            try ensure(text.contains("RONDO") && text.contains("Курган"), "OCR did not preserve English and Russian: \(text)")
            try text.write(to:out(id+".txt"),atomically:true,encoding:.utf8)
        case "qr-image", "qr-pdf":
            let values = try Extras.readBarcodes(in: id == "qr-image" ? img : pdf)
            try ensure(values.contains("rondo-qa-12345"), "Wrong QR payload: \(values)")
        case "sha":
            let hash = try Extras.sha256(img)
            print(hash)
        case "raw-info":
            let text = try Raw.shotInfo(i.appendingPathComponent("camera.dng"))
            try ensure(text.contains("QA Synthetic"), "Unexpected RAW metadata: \(text)")
        case "crop":
            try PhotoCrop.crop(img,normalized: CGRect(x:0.1,y:0.1,width:0.5,height:0.5),to:out("crop.png"))
            let cg = try Images.load(out("crop.png")).1
            try ensure(cg.width==500 && cg.height==350,"Wrong crop")
        case "edit":
            try Studio.apply(Studio.Edit(width: 100, height:nil,turns:1,ext:"png"),img,to:out("edit.png"))
            let cg = try Images.load(out("edit.png")).1
            try ensure(cg.width==100 && cg.height>100,"Wrong edit size")
        case "mosaic":
            try Studio.obscure(img,rects:[CGRect(x:0,y:0,width:0.5,height:0.5)],blur:false,to:out("pixelated.png"))
            try Studio.obscure(img,rects:[CGRect(x:0,y:0,width:0.5,height:0.5)],blur:true,to:out("blurred.png"))
            try ensure(try Data(contentsOf: img) != Data(contentsOf: out("pixelated.png")), "Mosaic unchanged")
        case "v-edit", "a-edit":
            let video=id=="v-edit"
            let r=EditResult(start:0.5,end:1.5,crop:video ? CGRect(x:10,y:10,width:160,height:120) : nil)
            try Editor.export(video ? vid : audio,r,to:out(video ? "trim.mp4":"trim.wav"),isVideo:video)
        case "preset":
            try Presets.run(Preset(title:"Fixture",kind:"image",ext:"png",height:123),img,to:out("preset.png"))
            let cg=try Images.load(out("preset.png")).1
            try ensure(cg.width==123,"Wrong image preset width")
            try Presets.run(Preset(title:"Fixture",kind:"video",ext:"mp4",height:120,mute:true),vid,to:out("preset.mp4"))
            try Presets.run(Preset(title:"Fixture",kind:"audio",ext:"mp3",bitrate:96),audio,to:out("preset.mp3"))
        case "pdf-pages":
            let source=i.appendingPathComponent("document.pdf")
            let merged=out("pages-fixture.pdf")
            try PDF.merge([source,source,pdf],to:merged)
            try PDFTools.select(merged,pages:"1,3",keep:true,to:out("kept.pdf"))
            try PDFTools.select(merged,pages:"2",keep:false,to:out("deleted.pdf"))
            try PDFTools.watermark(merged,text:"QA",to:out("watermarked.pdf"))
            try ensure(try PDF.open(out("kept.pdf")).pageCount==2,"PDF keep count")
            try ensure(try PDF.open(out("deleted.pdf")).pageCount==2,"PDF delete count")
            try ensure(try PDF.open(out("watermarked.pdf")).pageCount==3,"PDF watermark count")
        case "tags":
            try AudioTags.write(i.appendingPathComponent("song.mp3"),tags:["title":"QA title","artist":"Курган"],cover:NSImage(contentsOf:img),to:out("tagged.mp3"))
        case "icon":
            let folder=out("icon-folder")
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            guard let image=NSImage(contentsOf:img) else { throw RondoError("fixture image unreadable") }
            try CustomIcon.set(image,on:[folder])
            try ensure(try FileManager.default.contentsOfDirectory(atPath:folder.path).contains(where:{$0.hasPrefix("Icon")}),"Icon missing")
            try CustomIcon.set(nil,on:[folder])
        case "move":
            let from=out("move-source.txt")
            let target=out("move-target")
            try FileManager.default.createDirectory(at:target,withIntermediateDirectories:true)
            try Data("fixture".utf8).write(to:from)
            try Data("keep".utf8).write(to:target.appendingPathComponent("move-source.txt"))
            let results=try FileActions.move([from],to:target)
            try ensure(results.count==1 && !FileManager.default.fileExists(atPath:from.path),"Move did not move source")
            try ensure(try Data(contentsOf:results[0])==Data("fixture".utf8),"Move content changed")
            try ensure(try Data(contentsOf:target.appendingPathComponent("move-source.txt"))==Data("keep".utf8),"Move overwrote collision")
        case "metadata":
            let fields=Metadata.describe(vid)
            try ensure(!fields.isEmpty,"No metadata returned")
            print(fields)
        case "live-video":
            // Reconstruct from the actual Live Photo outputs in an isolated folder.
            let folder=out("live")
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            let local=folder.appendingPathComponent("source.mp4")
            try FileManager.default.copyItem(at:vid,to:local)
            let parts=try OutputPublication.run { try Studio.makeLive(local) }
            guard let photo=parts.first(where: { $0.pathExtension.lowercased()=="jpg" || $0.pathExtension.lowercased()=="heic" }) else {
                throw RondoError("No Live Photo still")
            }
            let extracted=try OutputPublication.run { [try Studio.extractLive(photo)] }[0]
            try ensure(FileManager.default.fileExists(atPath:extracted.path),"Live video missing")
        case "wheel":
            let synthetic=(0..<25).map { id in Operation(id:String(id),title:String(id),symbol:"film") { _ in [] } }
            let testPages=RadialController.pages(for:synthetic)
            try ensure(testPages.count==4,"Pagination should reach fourth page")
            try ensure(testPages.flatMap{$0}.filter{ ![RadialController.moreID,RadialController.backID].contains($0.id) }.map(\.id)==synthetic.map(\.id),"Pagination lost operations")
            for (name,kinds) in [("image",[Kind.image]),("video",[.video]),("audio",[.audio]),("mixed",[.image,.audio]),("pdf",[.pdf])] {
                for mode in Mode.allCases {
                    let ops=Catalog.operations(kinds:kinds,mode:mode)
                    guard !ops.isEmpty else { continue }
                    let pages=RadialController.pages(for:ops)
                    let ids=pages.flatMap { $0 }.filter { ![RadialController.moreID,RadialController.backID].contains($0.id) }.map(\.id)
                    try ensure(ids==ops.map(\.id), "Missing/reordered operation across wheel pages")
                    try ensure(pages.allSatisfy { $0.count<=9 }, "Wheel page too large")
                    let view=RadialView(frame:NSRect(x:0,y:0,width:380,height:426))
                    view.mode=mode; view.operations=pages[0]; view.files=[img]
                    try ensure(view.qaSectorIndex(at:CGPoint(x:190,y:236))==nil,"Center did not cancel")
                    for idx in view.operations.indices {
                        let angle=(CGFloat(idx)+0.5)*2*CGFloat.pi/CGFloat(view.operations.count)
                        let pt=CGPoint(x:190+120*sin(angle),y:236+120*cos(angle))
                        try ensure(view.qaSectorIndex(at:pt)==idx,"Incorrect wheel sector \(idx)")
                    }
                    guard let png=view.renderPNG(hover:0), !png.isEmpty else { throw RondoError("Offscreen wheel render failed") }
                    try png.write(to:out("wheel-\(name)-\(mode.rawValue).png"))
                }
            }
        default: throw RondoError("Unknown QA operation")
        }
        print("PASS \(id)")
    }
}
