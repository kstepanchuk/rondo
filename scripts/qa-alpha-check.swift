import CoreGraphics
import Foundation
import ImageIO
let url=URL(fileURLWithPath:CommandLine.arguments[1])
guard let src=CGImageSourceCreateWithURL(url as CFURL,nil), let image=CGImageSourceCreateImageAtIndex(src,0,nil) else { exit(1) }
var data=[UInt8](repeating:0,count:image.width*image.height*4)
let valid=data.withUnsafeMutableBytes { bytes -> Bool in
    guard let ctx=CGContext(data:bytes.baseAddress,width:image.width,height:image.height,bitsPerComponent:8,bytesPerRow:image.width*4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else{return false}
    ctx.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height))
    return true
}
guard valid else {exit(1)}
let alpha=stride(from:3,to:data.count,by:4).map {data[$0]}
guard let low=alpha.min(),let high=alpha.max(),low<20,high>235 else {print("No mixed transparency");exit(1)}
print("Alpha min=\(low) max=\(high)")
