import SwiftUI

typealias ViewState<V> = SwiftUI.State<V>
enum Palette {
    static let base = Color(red:0.071,green:0.075,blue:0.082)
    static let side = Color(red:0.097,green:0.103,blue:0.112)
    static let bar = Color(red:0.122,green:0.127,blue:0.137)
    static let lifted = Color(white:0.19)
    static let line = Color.white.opacity(0.085)
    static let ink = Color(white:0.92)
    static let muted = Color(red:0.636,green:0.657,blue:0.684)
    static let gold = Color(red:0.99,green:0.732,blue:0.38)
    static let red = Color(red:1.0,green:0.43,blue:0.41)
    static let green = Color(red:0.48,green:0.86,blue:0.67)
    static let shadow = Color(white:0.036)
}
extension View {
    func onPanel(_ tint: Color = Palette.bar, radius:CGFloat = 7) -> some View {
        self.background(tint,in:RoundedRectangle(cornerRadius:radius,style:.continuous))
    }
    func mono(_ size:CGFloat = 11) -> some View { self.font(.system(size:size,weight:.medium,design:.monospaced)).monospacedDigit() }
}

struct ActionStyle: ButtonStyle {
    var fill: Color = .clear
    var ink: Color = Palette.ink
    var height: CGFloat = 29
    var horizontal: CGFloat = 10
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration:Configuration) -> some View {
        StyledLabel(config:configuration,style:self).opacity(enabled ? 1 : 0.38)
    }
    struct StyledLabel: View {
        var config: ButtonStyleConfiguration
        var style: ActionStyle
        @ViewState private var over = false
        var body: some View {
            config.label
                .font(.system(size:12.5,weight:.medium))
                .foregroundStyle(style.ink)
                .lineLimit(1)
                .padding(.horizontal,style.horizontal)
                .frame(height:style.height)
                .contentShape(Rectangle())
                .onPanel(style.fill)
                .overlay(RoundedRectangle(cornerRadius:7,style:.continuous).fill(Color.white.opacity(config.isPressed ? 0.16 : over ? 0.085 : 0)).allowsHitTesting(false))
                .onHover { over = $0 }
        }
    }
}
struct Glyph: View {
    var icon: String
    var tip: String
    var color: Color = Palette.muted
    var selected = false
    let action: () -> Void
    init(_ icon:String,_ tip:String,color:Color = Palette.muted,selected:Bool = false,action:@escaping () -> Void) {
        self.icon = icon; self.tip = tip; self.color = color; self.selected = selected; self.action = action
    }
    var body: some View {
        Button(action:action) {
            Image(systemName:icon).font(.system(size:14,weight:.medium)).frame(width:19)
        }.buttonStyle(ActionStyle(fill:selected ? Palette.gold.opacity(0.13) : .clear,ink:selected ? Palette.gold : color,horizontal:6))
            .help(tip).accessibilityLabel(tip)
    }
}
struct Shortcut: View {
    let name: String
    init(_ name:String) { self.name = name }
    var body: some View {
        Text(name).mono(10.5).foregroundStyle(Palette.muted).padding(.horizontal,5).frame(minWidth:18,minHeight:18)
            .onPanel(Color.white.opacity(0.064),radius:4)
    }
}
struct Rule: View {
    var vertical = false
    var body: some View {
        Rectangle().fill(Palette.line).frame(width:vertical ? 1 : nil,height:vertical ? nil : 1)
    }
}

struct LensMark: View {
    var body: some View {
        Canvas { ctx, size in
            let w = min(size.width,size.height)
            ctx.translateBy(x:size.width/2,y:size.height/2)
            ctx.scaleBy(x:w/100,y:w/100)
            for i in 0..<6 {
                var p = Path()
                p.move(to:.init(x:-22,y:-39)); p.addLine(to:.init(x:20,y:-39))
                p.addLine(to:.init(x:31,y:-20)); p.addLine(to:.init(x:-11,y:-20))
                p.closeSubpath()
                ctx.fill(p,with:.color(Palette.gold.opacity(1 - Double(i)*0.074)))
                ctx.rotate(by:.degrees(60))
            }
            ctx.fill(Path(ellipseIn:CGRect(x:-9,y:-9,width:18,height:18)),with:.color(Palette.gold))
        }
        .aspectRatio(1,contentMode:.fit)
    }
}
struct EmptyMessage: View {
    var icon: String
    var title: String
    var text: String = ""
    var body: some View {
        VStack(spacing:10) {
            Image(systemName:icon).font(.system(size:28,weight:.light)).foregroundStyle(Palette.muted.opacity(0.68))
            Text(title).font(.system(size:14,weight:.medium)).foregroundStyle(Palette.ink.opacity(0.84))
            if !text.isEmpty { Text(text).font(.system(size:12)).foregroundStyle(Palette.muted).multilineTextAlignment(.center).lineSpacing(4) }
        }.padding(14).frame(maxWidth:.infinity,maxHeight:.infinity)
    }
}
struct Thumb: View {
    let asset: Asset
    var face: CGRect?
    @ViewState private var image: CGImage?
    var body: some View {
        ZStack {
            Palette.shadow
            if let image { Image(decorative:image,scale:1).resizable().aspectRatio(contentMode:.fit) }
        }.clipped().task(id:asset.id + String(describing:face)) {
            image = nil
            if let img = await Preview.image(asset,maxPixel:512), !Task.isCancelled {
                if let face {
                    let w = CGFloat(img.width), h = CGFloat(img.height)
                    let side = max(face.width*w,face.height*h) * 1.58
                    let crop = CGRect(x:face.midX*w-side/2, y:face.midY*h-side/2,width:side,height:side)
                    image = img.cropping(to:crop) ?? img
                } else { image = img }
            }
        }
    }
}

func bytes(_ value:Int64) -> String { ByteCountFormatter.string(fromByteCount:value,countStyle:.file) }
func day(_ date:Date) -> String {
    let c = Calendar.current.dateComponents([.year,.month,.day],from:date)
    return String(format:"%04d-%02d-%02d",c.year ?? 0,c.month ?? 0,c.day ?? 0)
}
