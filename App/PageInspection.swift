import SwiftUI
import WebKit

@MainActor final class PagePointer: ObservableObject {
    struct Target: Equatable {
        let viewID:ObjectIdentifier
        let x,y:CGFloat
        let action:String
    }
    @Published private(set) var target:Target?
    var enabled=false { didSet { if !enabled { clear() } } }
    private var revision=0
    func clear() { revision &+= 1; if target != nil { target=nil } }
    func point(in view:WKWebView,at selector:String,action:String,scrollIntoView:Bool=false,matching:String="",dwell:Bool=false) async {
        guard enabled, !Task.isCancelled else { return }
        revision &+= 1
        let ticket=revision
        let js = #"""
        const viewport=window.visualViewport;
        const w=viewport?.width||innerWidth,h=viewport?.height||innerHeight,ox=viewport?.offsetLeft||0,oy=viewport?.offsetTop||0;
        const candidates=selector.split(',').flatMap(s=>Array.from(document.querySelectorAll(s)));
        for(const el of candidates){
            if(match && (el.innerText||el.textContent||'').trim()!==match)continue;
            if(!el.getClientRects().length||getComputedStyle(el).visibility==='hidden')continue;
            if(reveal)el.scrollIntoView({block:'nearest',inline:'nearest',behavior:'instant'});
            const rect=el.getBoundingClientRect(), l=Math.max(0,rect.left-ox), t=Math.max(0,rect.top-oy),r=Math.min(w,rect.right-ox),b=Math.min(h,rect.bottom-oy);
            if(r-l<3||b-t<3)continue;
            const x=(l+r)*.5,y=(t+b)*.5;
            const hit=document.elementFromPoint(x+ox,y+oy);
            if(hit && hit!==el && !el.contains(hit) && !hit.contains(el))continue;
            return [x/w,y/h];
        }
        return [];
        """#
        let raw=try? await view.callAsyncJavaScript(js,arguments:["selector":selector,"reveal":scrollIntoView,"match":matching],in:nil,contentWorld:.defaultClient)
        guard ticket==revision, enabled, !Task.isCancelled else { return }
        guard let xy=raw as? [Double],xy.count==2,xy.allSatisfy({$0.isFinite && (0...1).contains($0)}) else {
            if target != nil { target=nil };return
        }
        let next=Target(viewID:ObjectIdentifier(view),x:CGFloat(xy[0]),y:CGFloat(xy[1]),action:action)
        if target != next { target=next }
        if dwell,view.window != nil,UIApplication.shared.applicationState == .active {
            var parent:UIView?=view
            while let layer=parent {
                if layer.isHidden || layer.alpha<0.1 { return }
                parent=layer.superview
            }
            try? await Task.sleep(for:.milliseconds(160))
        }
    }
}

struct AgentPointerOverlay: View {
    @ObservedObject var pointer:PagePointer
    let view:WKWebView
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body:some View {
        GeometryReader { proxy in
            if let target=pointer.target,target.viewID==ObjectIdentifier(view) {
                let x=proxy.size.width*target.x, y=proxy.size.height*target.y
                ZStack(alignment:.topLeading) {
                    Circle().stroke(Theme.cyan.opacity(0.9),lineWidth:1.7).frame(width:26,height:26).position(x:x,y:y)
                    Image(systemName:"cursorarrow").font(.system(size:24,weight:.bold)).foregroundStyle(Theme.cyan)
                        .shadow(color:.black.opacity(0.8),radius:1).position(x:x+8,y:y+10)
                    Text(target.action).font(.caption2.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal,6).padding(.vertical,3).background(Theme.paper.opacity(0.93),in:Capsule())
                        .position(x:max(42,min(proxy.size.width-42,x+24)),y:max(11,min(proxy.size.height-11,y+32)))
                }.frame(width:proxy.size.width,height:proxy.size.height,alignment:.topLeading)
                  .animation(reduced ? nil : .easeOut(duration:0.16),value:target)
            }
        }.allowsHitTesting(false).accessibilityHidden(true).clipped()
    }
}

@MainActor enum WebPageCapture {
    static func image(_ view:WKWebView) async throws -> UIImage {
        let bounds=view.bounds
        guard view.window != nil, bounds.width>=50,bounds.height>=50,bounds.width.isFinite,bounds.height.isFinite else {
            throw StudioError("网页尚未显示，无法取得本屏样图")
        }
        let config=WKSnapshotConfiguration()
        config.afterScreenUpdates=true
        let scale=max(1,view.traitCollection.displayScale)
        config.snapshotWidth=NSNumber(value:Double(min(bounds.width,1536*bounds.width/(scale*max(bounds.width,bounds.height)))))
        return try await withCheckedThrowingContinuation { continuation in
            view.takeSnapshot(with:config) { image,error in
                if let image { continuation.resume(returning:image) }
                else { continuation.resume(throwing:error ?? StudioError("未取得网页画面")) }
            }
        }
    }
}
