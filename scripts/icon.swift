import AppKit
import Foundation

// Render the same six-blade mark used in the toolbar at each target size.
func png(_ pixels:Int) throws -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:pixels,pixelsHigh:pixels,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bitmapFormat:[],bytesPerRow:0,bitsPerPixel:0)!
    NSGraphicsContext.saveGraphicsState()
    let ns = NSGraphicsContext(bitmapImageRep:rep)!
    NSGraphicsContext.current = ns
    let c = ns.cgContext
    c.scaleBy(x:CGFloat(pixels)/1024,y:CGFloat(pixels)/1024)
    let tile = NSBezierPath(roundedRect:NSRect(x:72,y:72,width:880,height:880),xRadius:201,yRadius:201)
    let grad = NSGradient(starting:NSColor(srgbRed:0.27,green:0.282,blue:0.296,alpha:1),ending:NSColor(srgbRed:0.055,green:0.063,blue:0.076,alpha:1))!
    grad.draw(in:tile,angle:-90)
    NSColor.white.withAlphaComponent(0.21).setStroke()
    tile.lineWidth = 4
    tile.stroke()
    c.translateBy(x:512,y:512)
    for i in 0..<6 {
        let factor = CGFloat(i) / 5
        c.setFillColor(NSColor(srgbRed:1-0.12*factor,green:0.835-0.39*factor,blue:0.49-0.29*factor,alpha:1).cgColor)
        c.move(to:.init(x:-161,y:305))
        c.addLine(to:.init(x:158,y:305)); c.addLine(to:.init(x:246,y:153)); c.addLine(to:.init(x:-73,y:153))
        c.closePath(); c.fillPath()
        c.rotate(by:CGFloat.pi/3)
    }
    c.setFillColor(NSColor(srgbRed:1,green:0.794,blue:0.435,alpha:1).cgColor)
    c.fillEllipse(in:CGRect(x:-73,y:-73,width:146,height:146))
    ns.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using:.png,properties:[:])!
}
let base = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
try FileManager.default.createDirectory(at:base,withIntermediateDirectories:true)
for n in [16,32,128,256,512] {
    for scale in [1,2] {
        let name = "icon_\(n)x\(n)" + (scale == 1 ? "" : "@2x") + ".png"
        try png(n*scale).write(to:base.appendingPathComponent(name))
    }
}
var ico = Data([0,0,1,0,6,0])
var content = Data()
func append32(_ x:Int) { var value = UInt32(x).littleEndian; withUnsafeBytes(of:&value) { ico.append(contentsOf:$0) } }
for n in [16,24,32,48,128,256] {
    let size = UInt8(n % 256)
    ico.append(contentsOf:[size,size,0,0,1,0,32,0])
    let data = try png(n)
    append32(data.count)
    append32(6+6*16+content.count)
    content.append(data)
}
ico.append(content)
try ico.write(to:URL(fileURLWithPath:"windows/LumaCull.ico"))
