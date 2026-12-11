// Runtime for the offline 无间梦境 extension. The build prepends the pinned HuaPi data and weight helpers.
function normalized(text) {
    return String(text || '').toLowerCase().replace(/artist:/g, '').replace(/[_·：:、-]/g, ' ').replace(/\s+/g, ' ').trim();
}
function relevance(query, fields) {
    const text = normalized(query);
    const parts = text.split(/[\s,，;；]+/).filter(x => x.length >= 2);
    let score = 0;
    fields.forEach((field, index) => {
        const value = normalized(field);
        if (!value || !text) return;
        const priority = index === 0 ? 6 : 1;
        if (value === text || (value.length >= 2 && text.includes(value))) score += 12 * priority;
        for (const token of parts) if (value.includes(token)) score += priority * Math.min(token.length, 12);
        if (index === 0) {
            const title = value.replace(/^[^\p{L}\p{N}]+/u,'').split(/[ (]/)[0];
            if (title.length >= 2 && text.includes(title)) score += 45;
        }
    });
    return score;
}
function modelMatch(recipe, model) {
    const full5 = model === 'nai-diffusion-5-full', full45 = model === 'nai-diffusion-4-5-full';
    if ((full5 && recipe.engine === 'nai5') || (full45 && recipe.engine === 'nai4.5')) return 2;
    if ((full5 || full45) && recipe.engine === 'universal') return 1;
    if (full45 && /V4\.5通用/i.test(recipe.paramsText)) return 1;
    return 0;
}
function artistTokens(mix) {
    return mix.split(/[,，]/).map(parseSingleWeightedToken).filter(t => t && /^artist:/i.test(t.core))
        .map(t => ({tag:t.core, weight:t.weight}));
}
function lookup(query, model) {
    const ranked = LIBRARY.recipes.map(r => {
        const title = normalized(r.name).replace(/^[^\p{L}\p{N}]+/u,'').split(/[ (]/)[0];
        const q = normalized(query);
        const named = q.length > 1 && (q.includes(normalized(r.id)) || q.includes(title) || title.includes(q));
        return {r,named,fit:modelMatch(r,model),score:relevance(query,[r.name,r.id,r.artistStr,r.posStr,r.group])};
    })
        .filter(x => x.score > 0).sort((a,b) => Number(b.named)-Number(a.named) || b.fit-a.fit || b.score-a.score).slice(0,3);
    const artists = LIBRARY.artists.map(a => ({a, score:relevance(query,[a.tag,a.note,a.group])}))
        .filter(x => x.score > 0).sort((a,b) => b.score-a.score).slice(0,8).map(x => ({tag:x.a.tag,note:x.a.note,group:x.a.group}));
    return {source:LIBRARY.source, currentModel:model, recipes:ranked.map(({r,fit}) => ({
        id:r.id,name:r.name,modelMatch:['跨版本或未标注，待测','上游标注通用','上游首选'][fit],
        artistString:r.artistStr, artists:artistTokens(r.artistStr), style:r.posStr, negative:r.negStr, parameters:r.paramsText
    })), artists};
}
function analyze(input) {
    const model = input.targetNAI?.id || '';
    if (input.phase === 'lookup') return lookup(input.goal,model);
    const draft = input.draft || {};
    const matches = lookup(input.goal,model);
    const guidance = [
        '以宿主当前选择的 NAI 生图模型为目标。按目标模型的画师样图与来源核验。配方推荐底模只作参考，不能修改用户的底模。',
        '结合当前文字与参考图判断线条、色块、光影、年代。写明原作名或画师时优先定向查找。还原动画时区分制作公司、人设师、原作漫画家；作品名与人物同名时防止带入角色与服装。',
        '原作还原用少数核心画师；均衡混搭按主画法、上色、局部光影分工；只有明确要求复合风才增加微权重候选。纯画风正面词不夹带背景、人物或服装，保留在 scene；画师和风格字段去重。尊重用户锁定的词与权重。',
        '若可用，调用 search_distiller 查询作品、画法或画师，再用 save_artist 的 source=distiller 保存选中标签。用 assemble_recipe 输出加权画师、正负 TAG 和本机可用参数。注明上游建议、模型推断和实际测图的区别。'
    ];
    const result = {target:model || '读取主任务 imageModel；不要自行猜测',guidance,
        recipes:matches.recipes.slice(0,1), artists:matches.artists.slice(0,5)};
    const goal = input.goal || '';
    const mode = goal.includes('复合混搭') ? 'rich_blend' : goal.includes('均衡混搭') ? 'balanced_mix' : goal.includes('原作还原') ? 'pure_original' : '';
    if (mode) result.modeAdvice = LIBRARY.modes[mode];
    const direction = Object.entries(LIBRARY.directions).find(([key,value]) => goal.includes(key) || (value.match(/【(.+?)】/)?.[1] && goal.includes(value.match(/【(.+?)】/)[1])));
    if (direction) result.styleDirection = direction[1];
    if (input.phase === 'review' && draft['画师串']) {
        const mix = draft['画师串'];
        const report = analyzeAndStabilizeArtists(mix, false);
        result.weightReview = {count:report.artistCount,total:report.totalWeight,upstreamOverloadHint:report.isOverloaded};
        if (report.isOverloaded) result.weightReview.comparisonMix = analyzeAndStabilizeArtists(mix,true).text.replace(/^year 2024, /,'');
        if (/(彩色动画|赛璐璐|防鬼图)/.test(input.goal || '')) {
            const comparison = sanitizeDistillAntiGhost(mix,draft['纯风格词'] || '',draft['草案负向'] || '');
            result.colorAnimeComparison = {...comparison, instruction:'这是画皮彩色动画分支的备选。若与用户点名的画师或保留项冲突，保留用户选择。'};
        }
    }
    if ((input.goal || '').includes('使用独立负面预设')) result.optionalNegative = {text:LIBRARY.negative};
    return result;
}
