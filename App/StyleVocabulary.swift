import Foundation

// The general tag dictionary also contains characters, objects and poses.
// Only exact entries in the painting vocabulary may enter the technique shot.
enum StyleVocabulary {
    private static let terms:[String:PaintTerm] = {
        var index=[String:PaintTerm]()
        for term in PaintTerm.all {
            for alias in [term.label,term.word,term.search]+term.aliases {
                index[StyleFilter.core(alias)]=term
            }
        }
        return index
    }()

    private static func positive(_ field:String)->Bool {
        // Never turn a negative or zero-weight group into a positive hint.
        field.range(of:#"(?:^|[\s,\[{])(?:-[\d.]+|\+?(?:0+\.?0*|\.0+))\s*::"#,
                    options:.regularExpression)==nil
    }

    private static func alternatives(_ input:[PaintTerm],negative:String)->[String] {
        let blocked=Set(LabCompiler.split(negative).compactMap { terms[StyleFilter.core($0)]?.label })
        var seen=Set<String>(),axes=Set<String>(),main=[String](),extra=[String]()
        for term in input {
            let tag=term.word.replacingOccurrences(of:"_",with:" ")
            let key=tag.replacingOccurrences(of:"-",with:" ")
            guard !blocked.contains(term.label),seen.insert(key).inserted,
                  !NegativeExperiment.newConflict(negative:negative,from:"",to:tag) else {continue}
            let axis=StyleRecognitionPlugin.axis(term.label)
            if main.count<5 && axes.insert(axis).inserted {main.append(tag)}
            else {extra.append(tag)}
        }
        guard let first=main.first else {return []}
        var result=[main.joined(separator:", ")]
        if main.count>1 {result.append(main.prefix((main.count+1)/2).joined(separator:", "))}
        if main.count>2 {result.append(first)}
        else {result+=extra.prefix(3-result.count)}
        return result
    }

    // On weak evidence try a shorter package before changing the approach.
    // A retrieved formula is only a fallback. Do not blend unrelated sources.
    static func packages(_ run:LabRun,negative:String)->[String] {
        guard run.strategy == .progressive,run.pinned==nil,run.priority==nil else {return []}
        var observed=[PaintTerm]()
        if let layers=run.layers {observed=layers.base.terms+layers.secondary.terms}
        for word in run.words.prefix(32) where positive(word) {
            if let term=terms[StyleFilter.core(word)] {observed.append(term)}
        }
        let direct=alternatives(observed,negative:negative)
        if !direct.isEmpty {return direct}
        let sources=eligible(run)
        for source in sources {
            let labels=fields(source,run).flatMap(LabCompiler.split).compactMap {terms[StyleFilter.core($0)]}
            let hints=alternatives(labels,negative:negative)
            if !hints.isEmpty {return hints}
        }
        // A local artist profile may suggest techniques when the catalogue
        // only gave us names. Its artist string is never part of these prompts.
        let profiles=StyleDatabase.shared.profiles
        let rejected=Set(FormulaSyntax.names(negative))
        for row in artistPool(run,library:[]) where !rejected.contains(row.tag) {
            guard let labels=profiles[String(row.tag.dropFirst(7))] else {continue}
            let hints=alternatives(labels.compactMap {terms[StyleFilter.core($0)]},negative:negative)
            if !hints.isEmpty {return hints}
        }
        return []
    }

    private static func eligible(_ run:LabRun)->[StyleFormula] {
        let matches=run.sources.filter { source in
            (run.originalModel==nil || source.model==run.originalModel) &&
            run.protections?[source.id] != .locked && source.kind != .uncertain &&
            run.bench?.eliminated(source.id) != true && source.positive.utf8.count<=16384 &&
            !source.source.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && source.intact
        }
        guard let atlas=run.atlas,atlas.runID==run.id else {return Array(matches.prefix(48))}
        var used=Set<String>()
        let shortlist=atlas.currentIDs.compactMap { key in matches.first { $0.id==key } }
        return Array((shortlist+matches).filter {used.insert($0.id).inserted}.prefix(48))
    }

    private static func fields(_ source:StyleFormula,_ run:LabRun)->[String] {
        let syntax=FormulaSyntax(source.positive)
        guard syntax.balanced else {return []}
        let allowed=run.protections?[source.id] == .full ? nil:run.allowedSlots(source)
        return syntax.parts.indices.compactMap { i in
            let field=syntax.parts[i]
            guard allowed?.contains(i) != false,positive(field) else {return nil}
            return field
        }
    }

    // Reuse the candidate ID across planning, auditing and checkpoint replay.
    private static func candidateID(_ run:LabRun,_ name:String)->UUID {
        var text=String(StyleFormula.hash([run.id.uuidString,name]).prefix(32))
        for i in [20,16,12,8] {text.insert("-",at:text.index(text.startIndex,offsetBy:i))}
        return UUID(uuidString:text) ?? UUID()
    }

    static func artistPool(_ run:LabRun,library:[ArtistRecord])->[ArtistRecord] {
        guard run.strategy == .progressive,run.pinned==nil,run.priority==nil else {return []}
        var names=Set<String>(),ids=Set<UUID>(),pool=[ArtistRecord]()
        var saved=[String:UUID](),owners=[UUID:String]()
        for item in library {
            let key=PromptBuilder.artistKey(item.tag)
            if saved[key]==nil {saved[key]=item.id}
            owners[item.id]=key
        }
        func include(_ row:ArtistRecord) {
            guard pool.count<56,let tag=FusionNames.clean(row.tag),
                  !row.source.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {return}
            let key=PromptBuilder.artistKey(tag)
            let bare=String(tag.dropFirst(7))
            guard !LabCompiler.banned.contains(bare),terms[bare]==nil,!names.contains(key) else {return}
            let id=saved[key] ?? row.id
            guard owners[id]==nil || owners[id]==key,ids.insert(id).inserted else {return}
            names.insert(key)
            var candidate=row
            candidate.id=id
            candidate.tag=tag
            pool.append(candidate)
        }
        for row in run.options {include(row)}
        guard pool.count<56 else {return pool}
        for source in eligible(run) {
            let excluded=Set(FormulaSyntax.names(source.negative))
            for field in fields(source,run) {
                for tag in FormulaSyntax.names(field) where !excluded.contains(tag) {
                    guard !names.contains(PromptBuilder.artistKey(tag)) else {continue}
                    let row=ArtistRecord(id:candidateID(run,tag),tag:tag,source:source.source,
                        evidence:String(source.title.prefix(160))+" · 原方画师，待独立实测",note:"逐位加入")
                    include(row)
                    if pool.count==56 {return pool}
                }
            }
        }
        return pool
    }
}
