import SwiftUI
import QuickLook
import WebKit

enum Theme {
    static let ink = Color(red:0.96,green:0.95,blue:1)
    static let paper = Color(red:0.057,green:0.061,blue:0.12)
    static let panel = Color(red:0.096,green:0.099,blue:0.18)
    static let rim = Color(red:0.30,green:0.29,blue:0.41)
    static let violet = Color(red:0.76,green:0.67,blue:1)
    static let cyan = Color(red:0.55,green:0.91,blue:0.90)
    static let action = LinearGradient(colors:[violet,Color(red:0.70,green:0.77,blue:1),cyan],startPoint:.leading,endPoint:.trailing)
    static let heading = Font.system(.largeTitle,design:.serif,weight:.bold)
}

struct DreamSky: View {
    let animated: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    @State private var visible=false
    @State private var lowPower=ProcessInfo.processInfo.isLowPowerModeEnabled

    var body: some View {
        let active=animated && visible && !reduced && !lowPower && phase == .active
        TimelineView(.animation(minimumInterval:1.0/20,paused:!active)) { tick in
            Canvas { context,size in
                let time=active ? tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy:240) * .pi / 12 : 0
                paint(context,size,time:time)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
        .onAppear { visible=true }.onDisappear { visible=false }
        .onReceive(NotificationCenter.default.publisher(for:.NSProcessInfoPowerStateDidChange)) { _ in lowPower=ProcessInfo.processInfo.isLowPowerModeEnabled }
    }
    private func paint(_ ctx:GraphicsContext,_ size:CGSize,time:Double) {
        let w=size.width,h=size.height
        guard w>0,h>0 else { return }
        let cx=w*0.71,cy=h*0.36,r=min(h*0.19,38)
        let moon=CGPoint(x:cx,y:cy)
        let haloRadius=r*1.85
        let halo=CGRect(x:cx-haloRadius,y:cy-haloRadius,width:2*haloRadius,height:2*haloRadius)
        ctx.fill(Path(ellipseIn:halo),with:.radialGradient(Gradient(colors:[Theme.violet.opacity(0.29),Theme.violet.opacity(0.12),.clear]),center:moon,startRadius:r*0.4,endRadius:haloRadius))
        var crescent=Path()
        crescent.move(to:CGPoint(x:cx+r*0.42,y:cy-r))
        crescent.addCurve(to:CGPoint(x:cx+r*0.90,y:cy+r*0.57),control1:CGPoint(x:cx-r*1.37,y:cy-r*0.46),control2:CGPoint(x:cx-r*0.26,y:cy+r*1.64))
        crescent.addCurve(to:CGPoint(x:cx+r*0.42,y:cy-r),control1:CGPoint(x:cx-r*0.23,y:cy+r*0.94),control2:CGPoint(x:cx-r*0.54,y:cy-r*0.28))
        crescent.closeSubpath();ctx.fill(crescent,with:.linearGradient(Gradient(colors:[Theme.ink,Theme.violet]),startPoint:CGPoint(x:cx,y:cy-r),endPoint:CGPoint(x:cx,y:cy+r)))
        var orbit=ctx; orbit.translateBy(x:cx,y:cy); orbit.rotate(by:.degrees(-14+sin(time)*1.8))
        orbit.stroke(Path(ellipseIn:CGRect(x:-r*2.4,y:-r*0.46,width:r*4.8,height:r*0.92)),with:.color(Theme.violet.opacity(0.45)),lineWidth:0.7)
        let orbitX=CGFloat(cos(time))*r*2.4, orbitY=CGFloat(sin(time))*r*0.46
        orbit.fill(Path(ellipseIn:CGRect(x:orbitX-1.5,y:orbitY-1.5,width:3,height:3)),with:.color(Theme.cyan))
        let drift=CGFloat(sin(time))*h*0.045
        var veil=Path()
        veil.move(to:CGPoint(x:w*0.23,y:h*0.42))
        veil.addCurve(to:CGPoint(x:w,y:h*0.36),control1:CGPoint(x:w*0.48,y:h*0.22+drift),control2:CGPoint(x:w*0.68,y:h*1.08+drift))
        veil.addCurve(to:CGPoint(x:w*0.23,y:h*0.42),control1:CGPoint(x:w*0.69,y:h*1.20+drift),control2:CGPoint(x:w*0.49,y:h*0.28+drift))
        veil.closeSubpath()
        let veilColors=Gradient(colors:[.clear,Theme.violet.opacity(0.14),Theme.cyan.opacity(0.28),.clear])
        ctx.fill(veil,with:.linearGradient(veilColors,startPoint:CGPoint(x:w*0.23,y:0),endPoint:CGPoint(x:w,y:0)))
        for i in 0..<3 {
            let drift=CGFloat(sin(time+Double(i)*0.9))*h*0.035, offset=CGFloat(i)*h*0.12
            var line=Path(); line.move(to:CGPoint(x:-5,y:h*0.60+offset))
            line.addCurve(to:CGPoint(x:w+5,y:h*0.49+offset*0.32),control1:CGPoint(x:w*0.32,y:h*(0.30+CGFloat(i)*0.04)+drift),control2:CGPoint(x:w*0.68,y:h*1.04-offset+drift))
            let gradient=Gradient(stops:[.init(color:.clear,location:0),.init(color:.clear,location:0.22),
                .init(color:Theme.violet.opacity(i==0 ? 0.85:0.42),location:0.61),.init(color:Theme.cyan.opacity(0.70),location:0.82),.init(color:.clear,location:1)])
            ctx.stroke(line,with:.linearGradient(gradient,startPoint:.zero,endPoint:CGPoint(x:w,y:h)),lineWidth:i==0 ? 1.65:0.75)
        }
        for i in 0..<13 {
            let x=w*CGFloat((i*73+19)%101)/100, y=h*CGFloat((i*31+7)%65)/100
            let brightness=0.42+0.27*sin(time+Double(i))
            let radius:CGFloat=i==8 ? 4:0.7+CGFloat(i%3)*0.34
            if radius>3 {
                var star=Path(); star.move(to:CGPoint(x:x,y:y-radius*1.65));star.addLine(to:CGPoint(x:x+0.9,y:y-0.9));star.addLine(to:CGPoint(x:x+radius,y:y));star.addLine(to:CGPoint(x:x+0.9,y:y+0.9));star.addLine(to:CGPoint(x:x,y:y+radius*1.65));star.addLine(to:CGPoint(x:x-0.9,y:y+0.9));star.addLine(to:CGPoint(x:x-radius,y:y));star.addLine(to:CGPoint(x:x-0.9,y:y-0.9));star.closeSubpath();ctx.fill(star,with:.color(Theme.ink.opacity(0.8)))
            } else { ctx.fill(Path(ellipseIn:CGRect(x:x,y:y,width:radius,height:radius)),with:.color(Theme.ink.opacity(brightness))) }
        }
    }
}

struct DreamHeading: View {
    let title:String
    var detail:String?=nil
    var expanded=false
    var animate=false
    var body: some View {
        ZStack(alignment:.bottomLeading) {
            DreamSky(animated:animate)
            VStack(alignment:.leading,spacing:4) {
                if let detail { Text(detail).font(.caption.monospaced()).foregroundStyle(Theme.cyan) }
                Text(title).font(expanded ? Theme.heading : .system(.title2,design:.serif,weight:.bold)).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
            }.padding(.bottom,expanded ? 10:4)
        }.frame(height:expanded ? 144:56).frame(maxWidth:.infinity,alignment:.leading)
    }
}

struct DreamEntry: View {
    let title:String
    let symbol:String
    var value:String?=nil
    let action:()->Void
    var body:some View {
        Button(action:action) {
            HStack(spacing:12) {
                Image(systemName:symbol).frame(width:24).foregroundStyle(Theme.violet)
                Text(title).foregroundStyle(Theme.ink)
                Spacer()
                if let value { Text(value).font(.caption).foregroundStyle(.secondary) }
                Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)
            }.frame(minHeight:44).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct OriginalImagePreview: UIViewControllerRepresentable {
    let url:URL
    final class Coordinator:NSObject,QLPreviewControllerDataSource {
        let url:URL
        init(_ url:URL) { self.url=url }
        func numberOfPreviewItems(in controller:QLPreviewController)->Int { 1 }
        func previewController(_ controller:QLPreviewController,previewItemAt index:Int)->QLPreviewItem { url as NSURL }
    }
    func makeCoordinator()->Coordinator { Coordinator(url) }
    func makeUIViewController(context:Context)->QLPreviewController {
        let controller=QLPreviewController();controller.dataSource=context.coordinator;return controller
    }
    func updateUIViewController(_ controller:QLPreviewController,context:Context) {}
}
