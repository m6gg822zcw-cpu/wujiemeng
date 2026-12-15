import SwiftUI

struct WorkflowProgress:View {
    @ObservedObject var agent:AgentEngine
    let run:LabRun
    private var composition:String {
        if agent.progressive && !agent.contentActivity.isEmpty {return agent.contentActivity}
        return run.contentProgress ?? (run.frozen ? "已锁定构图":"待校准")
    }
    private var discovery:String {
        if agent.progressive && !agent.styleActivity.isEmpty {return agent.styleActivity}
        if !run.sources.isEmpty || !run.options.isEmpty {return run.sourceSummary}
        return run.styleProgress ?? (run.pinned==nil ? "等待检索":"已指定完整配方")
    }
    private func row(_ icon:String,_ title:String,_ label:String,_ tint:Color)->some View {
        HStack(alignment:.firstTextBaseline,spacing:8) {
            Image(systemName:icon).frame(width:18).foregroundStyle(tint)
            Text(title).foregroundStyle(tint)
            Text(label).frame(maxWidth:.infinity,alignment:.leading).lineLimit(3)
        }.font(.caption)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            row(run.frozen ? "checkmark.circle.fill":"viewfinder","构图",composition,Theme.cyan)
            row("paintpalette","画风",discovery,Theme.violet)
            if let bench=run.bench {
                row("square.stack.3d.up","验证",bench.note,Theme.cyan)
            }
            if !run.repair.trace.isEmpty {
                DisclosureGroup("查看修正与跳过原因") {
                    ForEach(Array(run.repair.trace.indices.reversed()),id:\.self) { i in
                        Text(run.repair.trace[i]).frame(maxWidth:.infinity,alignment:.leading)
                            .foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }.font(.caption)
            }
        }
    }
}

struct AspectChoice:View {
    @ObservedObject var store:StudioStore
    var body:some View {
        Button {
            var s=store.settings
            s.fixedOutputSize=false
            s.followAspect=true
            if let size=store.reference?.size {s.matchAspect(size)}
            store.settings=s
        } label:{
            Label("跟随原图比例",systemImage:store.settings.followsReference ? "checkmark":"aspectratio")
        }
    }
}

struct CanvasNotice:View {
    @ObservedObject var store:StudioStore
    var body:some View {
        if let size=store.reference?.size {
            if store.settings.aspectMismatch(size) {
                Label("画幅与参考图差异较大，可能改变构图。可在出图尺寸选择跟随原图。",systemImage:"exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            } else if store.settings.followsReference {
                Label("跟随原图比例 · 已对齐可用尺寸",systemImage:"aspectratio").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

