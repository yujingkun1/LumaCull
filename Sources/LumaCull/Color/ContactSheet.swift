import Foundation
import CoreText
import ImageIO
import UniformTypeIdentifiers

/// A4 print proof. Paint only one page at a time, retaining no full-size originals.
struct ProofPageLayout: Sendable {
    struct Cell:Sendable {
        let asset:Asset
        let stars:Int
    }
    struct Page:Sendable { let url:URL; let missing:[String] }
    var columns = 4
    var heading = ""
    var showStars = true
    var featured:Bool { columns == 3 }
    var capacity:Int { featured ? 12 : 20 }
    func count(_ total:Int) -> Int { (total+capacity-1) / capacity }

    func save(_ cells:[Cell],page:Int,folder:URL) async throws -> Page {
        let rendered = try await raster(cells,page:page)
        let name = String(format:"LumaCull - 联系表 %03d",page+1)
        let output = try await Grading.publishJPEG(rendered.jpeg,base:name,into:folder)
        return Page(url:output,missing:rendered.missing)
    }

    func raster(_ cells:[Cell],page:Int) async throws -> (jpeg:Data,missing:[String]) {
        try Task.checkCancellation()
        guard [3,4].contains(columns), page >= 0, page < count(cells.count) else {
            throw PresetError("请先选择照片")
        }
        let drawing = try Drawing()
        let first = page*capacity
        let last = min(first+capacity,cells.count)
        let pages = count(cells.count)
        let title = heading.trimmingCharacters(in:.whitespacesAndNewlines)
        drawing.header(title:title.isEmpty ? "选片联系表" : title, page:page+1, pages:pages, total:cells.count)
        var missing = [String]()
        for index in first..<last {
            try Task.checkCancellation()
            let item = cells[index]
            let cg = await Preview.image(item.asset,maxPixel:featured ? 850 : 660)
            if cg == nil { missing.append(item.asset.url.lastPathComponent) }
            let width = (2256 - CGFloat(columns-1)*36) / CGFloat(columns)
            let height = featured ? 731.0 : 584.0
            let x = 112 + CGFloat((index-first)%columns)*(width+36)
            let y = 290 + CGFloat((index-first)/columns)*(height+26)
            drawing.tile(cg,area:CGRect(x:x,y:y,width:width,height:height),index:index+1,
                         name:item.asset.name,stars:showStars ? item.stars : 0)
        }
        try Task.checkCancellation()
        return (try drawing.jpeg(),missing)
    }

    private final class Drawing {
        let pageHeight:CGFloat = 3508
        let c:CGContext
        let ink = CGColor(gray:0.12,alpha:1)
        let muted = CGColor(gray:0.38,alpha:1)
        let gold = CGColor(red:0.63,green:0.34,blue:0.065,alpha:1)
        init() throws {
            guard let space = CGColorSpace(name:CGColorSpace.sRGB),
                  let c = CGContext(data:nil,width:2480,height:3508,bitsPerComponent:8,bytesPerRow:0,
                                    space:space,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else {
                throw PresetError("没有足够的内存创建联系表")
            }
            self.c = c
            c.setFillColor(CGColor(red:0.991,green:0.985,blue:0.973,alpha:1))
            c.fill(CGRect(x:0,y:0,width:2480,height:3508))
            c.interpolationQuality = .high
        }
        func rect(_ r:CGRect) -> CGRect { CGRect(x:r.minX,y:pageHeight-r.maxY,width:r.width,height:r.height) }
        func label(_ text:String, x:CGFloat, y:CGFloat, width:CGFloat, size:CGFloat,
                   face:String = "HelveticaNeue-Medium", color:CGColor? = nil, right:Bool = false) {
            let font = CTFontCreateWithName(face as CFString,size,nil)
            let attributes:[NSAttributedString.Key:Any] = [
                .init(kCTFontAttributeName as String):font,
                .init(kCTForegroundColorAttributeName as String):color ?? ink
            ]
            func line(_ str:String) -> CTLine {
                CTLineCreateWithAttributedString(NSAttributedString(string:str,attributes:attributes))
            }
            let compact = text.components(separatedBy:.controlCharacters).joined(separator:" ")
            var row = line(compact)
            if CTLineGetTypographicBounds(row,nil,nil,nil) > width {
                row = CTLineCreateTruncatedLine(row,width,.middle,line("…")) ?? line("…")
            }
            let shift = right ? width - CGFloat(CTLineGetTypographicBounds(row,nil,nil,nil)) : 0
            c.textPosition = CGPoint(x:x+shift,y:pageHeight-y)
            CTLineDraw(row,c)
        }
        func divider(at y:CGFloat) {
            c.setFillColor(CGColor(gray:0.66,alpha:1))
            c.fill(rect(CGRect(x:112,y:y,width:2256,height:1.5)))
        }
        func header(title:String,page:Int,pages:Int,total:Int) {
            label("L U M A C U L L     /     P R O O F S",x:112,y:108,width:1050,size:26,face:"HelveticaNeue-Bold",color:gold)
            label(title,x:107,y:206,width:1760,size:66,face:"HelveticaNeue-Bold")
            label(String(format:"%02d  /  %02d",page,pages),x:1890,y:202,width:478,size:45,face:"Menlo-Regular",right:true)
            divider(at:246)
            divider(at:3346)
            label("拾光    LumaCull",x:112,y:3414,width:950,size:30,face:"HelveticaNeue-Bold")
            label("\(total) PHOTOGRAPHS     ·     \(page) / \(pages)",x:1330,y:3414,width:1038,size:25,face:"Menlo-Regular",color:muted,right:true)
        }
        func tile(_ cg:CGImage?,area:CGRect,index:Int,name:String,stars:Int) {
            let view = CGRect(x:area.minX,y:area.minY,width:area.width,height:area.height-108)
            c.setFillColor(CGColor(gray:0.935,alpha:1)); c.fill(rect(view))
            if let cg {
                let scale = min(view.width / CGFloat(cg.width),view.height / CGFloat(cg.height))
                let w = CGFloat(cg.width)*scale, h = CGFloat(cg.height)*scale
                c.draw(cg,in:rect(CGRect(x:view.midX-w/2,y:view.midY-h/2,width:w,height:h)))
            } else {
                label("无法读取预览",x:view.minX+24,y:view.midY,width:view.width-48,size:26,color:muted)
            }
            let rating = min(5,max(0,stars))
            let w = rating > 0 ? CGFloat(rating)*32+14 : 0
            label(name,x:area.minX,y:view.maxY+44,width:area.width-w,size:30)
            if rating > 0 {
                label(String(repeating:"★",count:rating),x:area.maxX-w,y:view.maxY+44,width:w,size:28,color:gold,right:true)
            }
            label(String(format:"%04d",index),x:area.minX,y:view.maxY+81,width:area.width,size:24,face:"Menlo-Regular",color:muted)
        }
        func jpeg() throws -> Data {
            let bytes = NSMutableData()
            guard let image = c.makeImage(),
                  let dest = CGImageDestinationCreateWithData(bytes,UTType.jpeg.identifier as CFString,1,nil) else { throw PresetError("联系表绘制失败") }
            let options:[CFString:Any] = [kCGImagePropertyDPIWidth:300,kCGImagePropertyDPIHeight:300,kCGImageDestinationLossyCompressionQuality:0.94]
            CGImageDestinationAddImage(dest,image,options as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw PresetError("联系表编码失败") }
            return bytes as Data
        }
    }
}
