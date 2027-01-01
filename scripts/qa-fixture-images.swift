// Local synthetic fixtures; no screen capture, no live UI, no user files.
import AppKit
import CoreImage
import CoreText
import ImageIO
import UniformTypeIdentifiers

let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let w = 1000, h = 700
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w*4, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0,y: 0,width: w,height: h))
for (i, text) in ["RONDO QA TEST 12345", "Привет, Курган 67890"].enumerated() {
    let att = NSAttributedString(string: text, attributes: [
        .font: NSFont.systemFont(ofSize: 55, weight: .semibold),
        .foregroundColor: NSColor.black
    ])
    let line = CTLineCreateWithAttributedString(att)
    ctx.textPosition = CGPoint(x: 60, y: 570 - i*90)
    CTLineDraw(line, ctx)
}
let qr = CIFilter(name: "CIQRCodeGenerator")!
qr.setValue(Data("rondo-qa-12345".utf8), forKey: "inputMessage")
qr.setValue("M", forKey: "inputCorrectionLevel")
let q = qr.outputImage!.transformed(by: CGAffineTransform(scaleX: 9, y: 9))
ctx.interpolationQuality = .none
ctx.draw(CIContext(options: [.useSoftwareRenderer: true]).createCGImage(q, from: q.extent)!, in: CGRect(x: 80,y: 80,width: q.extent.width,height: q.extent.height))
let img = ctx.makeImage()!
let dest = CGImageDestinationCreateWithURL(dir.appendingPathComponent("photo.png") as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest,img,nil); precondition(CGImageDestinationFinalize(dest))
// Synthetic teddy bear with a clear foreground/background, for Vision masks.
ctx.setFillColor(NSColor(red:0.87,green:0.91,blue:0.96,alpha:1).cgColor)
ctx.fill(CGRect(x:0,y:0,width:w,height:h))
func oval(_ x:CGFloat,_ y:CGFloat,_ width:CGFloat,_ height:CGFloat,_ c:NSColor) {
  ctx.setFillColor(c.cgColor);ctx.fillEllipse(in:CGRect(x:x,y:y,width:width,height:height))
}
let brown=NSColor(red:0.62,green:0.35,blue:0.17,alpha:1)
let gold=NSColor(red:0.83,green:0.59,blue:0.36,alpha:1)
oval(270,60,460,80,NSColor.black.withAlphaComponent(0.13))
oval(360,120,280,300,brown)
oval(250,220,165,155,brown);oval(585,220,165,155,brown)
oval(340,82,150,155,brown);oval(510,82,150,155,brown)
oval(310,470,140,130,brown);oval(550,470,140,130,brown)
oval(335,495,90,80,gold);oval(575,495,90,80,gold)
oval(330,350,340,270,brown)
oval(400,220,200,170,gold)
oval(405,440,35,42,.black);oval(560,440,35,42,.black)
oval(437,375,130,95,gold);oval(478,426,44,32,.black)
let object=ctx.makeImage()!
let objectDest=CGImageDestinationCreateWithURL(dir.appendingPathComponent("object.png") as CFURL,UTType.png.identifier as CFString,1,nil)!
CGImageDestinationAddImage(objectDest,object,nil);precondition(CGImageDestinationFinalize(objectDest))
