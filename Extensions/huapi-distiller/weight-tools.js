// 经授权适配，仅供非商业使用，详见 NOTICE.txt。
function parseSingleWeightedToken(rawToken) {
    let t = String(rawToken || '').trim();
    if (!t) return null;

    // 匹配 NAI 数字权重语法: 1.25::tag:: 或 1.25::tag
    const numMatch = t.match(/^(-?\d+(?:\.\d+)?)\s*::\s*([\s\S]+?)(?:\s*::)?$/);
    if (numMatch) {
        const w = parseFloat(numMatch[1]);
        const cleanCore = numMatch[2].replace(/^[{[]+|[}\]]+$/g, '').trim();
        return {
            core: cleanCore,
            weight: Number.isFinite(w) ? w : 1.0,
            originType: 'numeric'
        };
    }

    // 匹配传统大括号与方括号层数
    let curly = 0;
    let square = 0;
    while (t.startsWith('{') && t.endsWith('}') && t.length > 2) {
        curly++;
        t = t.slice(1, -1).trim();
    }
    if (curly === 0) {
        while (t.startsWith('[') && t.endsWith(']') && t.length > 2) {
            square++;
            t = t.slice(1, -1).trim();
        }
    }
    if (curly > 0) {
        // 1层{}=1.10, 2层{{}}=1.20, 3层{{{}}}=1.30，直观精确对齐常用数字梯度
        const mappedW = Math.min(1.6, Math.round((1 + curly * 0.1) * 100) / 100);
        return { core: t, weight: mappedW, originType: 'braces' };
    }
    if (square > 0) {
        const mappedW = Math.max(0.5, Math.round((1 - square * 0.1) * 100) / 100);
        return { core: t, weight: mappedW, originType: 'braces' };
    }
    return { core: t, weight: 1.0, originType: 'plain' };
}

function analyzeAndStabilizeArtists(rawArtistStr, forceNormalize = false) {
    if (!rawArtistStr || !rawArtistStr.trim()) {
        return { text: '', artistCount: 0, totalWeight: 0, isOverloaded: false };
    }
    const tokens = rawArtistStr.split(/[,，]+/).map(s => s.trim()).filter(Boolean);
    const parsedList = tokens.map(parseSingleWeightedToken).filter(Boolean);

    const yearItems = [];
    const artistItems = [];
    parsedList.forEach(item => {
        if (/^(?:year\s+\d{4}|\d{4}s\s*\(style\)|retro\s+artstyle)$/i.test(item.core)) {
            yearItems.push({ core: item.core, weight: 1.0 });
        } else {
            artistItems.push(item);
        }
    });

    let rawTotalWeight = artistItems.reduce((sum, a) => sum + (Number.isFinite(a.weight) ? a.weight : 1.0), 0);
    rawTotalWeight = Math.round(rawTotalWeight * 100) / 100;
    const count = artistItems.length;
    // 多画师（≥3位）且总权重超过 2.35，或者存在单画师权重 > 1.35 与其他画师混搭时，极易引发潜空间撕裂出鬼图
    const isOverloaded = (count >= 3 && rawTotalWeight > 2.35) || (count >= 2 && rawTotalWeight > 2.55);

    if (forceNormalize && count > 0) {
        // 按原有权重从高到低排序，重塑为大神级「金字塔递减微权重」
        artistItems.sort((a, b) => b.weight - a.weight);
        // 若 wlop / sakimichan / ito junji 等高侵略性画师混在多画师(>2)首位，适度降为副位以保五官稳定
        if (count >= 3 && /\b(?:wlop|sakimichan|quasarcake|lm7)\b/i.test(artistItems[0].core)) {
            const saferIdx = artistItems.findIndex(a => !/\b(?:wlop|sakimichan|quasarcake|lm7)\b/i.test(a.core));
            if (saferIdx > 0) {
                const temp = artistItems[0];
                artistItems[0] = artistItems[saferIdx];
                artistItems[saferIdx] = temp;
            }
        }

        const pyramidTemplates = {
            1: [1.05],
            2: [0.85, 0.50],
            3: [0.80, 0.50, 0.35],
            4: [0.75, 0.50, 0.35, 0.25],
            5: [0.75, 0.45, 0.35, 0.25, 0.20],
            6: [0.70, 0.45, 0.35, 0.25, 0.20, 0.15]
        };
        const tpl = pyramidTemplates[Math.min(count, 6)];
        artistItems.forEach((item, idx) => {
            if (idx < tpl.length) {
                item.weight = tpl[idx];
            } else {
                item.weight = 0.15;
            }
            // 对 wlop 在多画师串中强制限权 <= 0.35 防止画面油腻崩脸
            if (count >= 3 && /\bwlop\b/i.test(item.core) && item.weight > 0.35) {
                item.weight = 0.30;
            }
        });
        rawTotalWeight = Math.round(artistItems.reduce((s, a) => s + a.weight, 0) * 100) / 100;
    }

    const isNum = true;
    const finalTokens = [
        ...(yearItems.length > 0 ? yearItems : [{ core: 'year 2024', weight: 1.0 }]),
        ...artistItems
    ].map(it => {
        const w = Math.round(it.weight * 100) / 100;
        if (Math.abs(w - 1.0) < 0.03) return it.core;
        if (isNum) return `${w}::${it.core}::`;
        const layers = w > 1 ? Math.max(1, Math.min(5, Math.round((w - 1) / 0.1))) : Math.max(1, Math.min(4, Math.round((1 - w) / 0.1)));
        return w > 1 ? ('{'.repeat(layers) + it.core + '}'.repeat(layers)) : ('['.repeat(layers) + it.core + ']'.repeat(layers));
    });

    return {
        text: finalTokens.join(', '),
        artistCount: count,
        totalWeight: rawTotalWeight,
        isOverloaded: !forceNormalize && isOverloaded
    };
}

function sanitizeDistillAntiGhost(rawArtistStr, rawPosStr, rawNegStr) {
    const isNum = true;
    const formatTok = (core, w) => {
        const cleanW = Math.round(w * 100) / 100;
        if (Math.abs(cleanW - 1.0) < 0.03) return core;
        if (isNum) return `${cleanW}::${core}::`;
        const layers = cleanW > 1 ? Math.max(1, Math.min(3, Math.round((cleanW - 1) / 0.1))) : Math.max(1, Math.min(3, Math.round((1 - cleanW) / 0.1)));
        return cleanW > 1 ? ('{'.repeat(layers) + core + '}'.repeat(layers)) : ('['.repeat(layers) + core + ']'.repeat(layers));
    };

    // 1. 净化画师串：压制超过 1.10 的极端高权，剔除或降权小样本线稿画师 matsushima akira，限制 anime screencap <= 0.95
    const artSeen = new Set();
    const rawArtTokens = (rawArtistStr || '').split(/[,，]+/).map(s => s.trim()).filter(Boolean);
    const cleanArtList = [];
    rawArtTokens.forEach(tok => {
        const p = parseSingleWeightedToken(tok);
        if (!p || !p.core) return;
        const low = p.core.toLowerCase();
        if (artSeen.has(low)) return;
        // 剔除会导致黑白草稿鬼图的原著漫画家与小样本设定稿画师
        if (/\b(?:gotouge\s+koyoharu|akutami\s+gege|fujimoto\s+tatsuki|matsushima\s+akira|thick\s+outline)\b/i.test(low)) {
            return;
        }
        artSeen.add(low);
        let w = Number.isFinite(p.weight) ? p.weight : 1.0;
        if (/anime\s+screencap/i.test(low)) w = Math.min(0.95, w);
        else if (w > 1.10) w = 1.08;
        cleanArtList.push(formatTok(p.core, w));
    });

    // 若是鬼灭之刃且没有美型五官托底画师，自动补入 0.38::artist:ciloranko:: 防止飞碟社截图帧把脸画崩
    const joinedArtLow = cleanArtList.join(', ').toLowerCase();
    if (/kimetsu\s+no\s+yaiba/i.test(joinedArtLow) && !/ciloranko|ask\s*\(askzy\)|rei\s*\(sanbonzakura\)/i.test(joinedArtLow)) {
        cleanArtList.push(formatTok('artist:ciloranko', 0.38));
    }

    // 2. 净化正面画风词：凡是在画师串里已经写过的词（如 anime screencap, official art, year xxxx）一律从正面词去重！并剔除毁脸的 thick outline
    const rawPosTokens = (rawPosStr || '').split(/[,，]+/).map(s => s.trim()).filter(Boolean);
    const cleanPosList = [];
    rawPosTokens.forEach(tok => {
        const p = parseSingleWeightedToken(tok);
        if (!p || !p.core) return;
        const low = p.core.toLowerCase();
        if (artSeen.has(low)) return; // 跨框严格去重！
        if (/^(?:year\s+\d{4}|\d{4}s\s*\(style\)|thick\s+outline|bold\s+lineart|anime\s+screencap)$/i.test(low)) return;
        artSeen.add(low);
        let w = Number.isFinite(p.weight) ? p.weight : 1.0;
        if (w > 1.10) w = 1.05;
        cleanPosList.push(formatTok(p.core, w));
    });

    // 3. 净化负面词：剥离 2.0::manga::, 1.8::monochrome:: 等会炸毁潜空间的极端高权，保留 预设 原生权重不动
    let cleanNeg = (rawNegStr || '').trim();
    cleanNeg = cleanNeg.replace(/\b(?:1\.[5-9]|2\.\d+|3\.\d+)\s*::\s*(manga|comic|monochrome|greyscale|sketch|rough\s+sketch|screentones)\s*::/gi, '$1');

    return {
        artistStr: cleanArtList.join(', '),
        posStr: cleanPosList.join(', '),
        negStr: cleanNeg
    };
}
