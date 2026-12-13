"""Local prompt expansion, style ranking and paired visual feedback. No image persistence."""
import hashlib
import io
import math
import re
from concurrent.futures import ThreadPoolExecutor
from functools import lru_cache

import numpy as np
from PIL import Image, ImageOps


class Tipo:
    def __init__(self, path):
        from llama_cpp import Llama
        self.size = path.stat().st_size
        self.llm = Llama(model_path=str(path), n_ctx=1024, n_batch=128, n_threads=2,
                         n_threads_batch=2, n_gpu_layers=0, use_mmap=True, verbose=False)

    @lru_cache(maxsize=32)
    def expand(self, prefix):
        seed = int(hashlib.sha256(prefix.encode()).hexdigest()[:7], 16)
        result = self.llm.create_completion(prompt=prefix, max_tokens=120, temperature=.55, top_p=.91,
                                            top_k=50, repeat_penalty=1.08, stop=["\n", "<|"], seed=seed)
        return result["choices"][0]["text"].strip(), result["usage"]["completion_tokens"]


def parallel(model, raw):
    # One job at a time, two independent sessions, one ONNX thread each.
    with ThreadPoolExecutor(max_workers=1, thread_name_prefix="kaloscope") as worker:
        future = worker.submit(model.aux.scores, raw)
        content, hit = model.scores(raw)
        style, aux_hit = future.result()
    return content, style, hit and aux_hit


def clean(value):
    return " ".join(value.replace("_", " ").split())


def top_artists(model, scores, count=3):
    ranked = []
    seen = set()
    for index in np.argsort(-scores, kind="stable"):
        if model.labels[index][1] != 1:
            continue
        name = clean(model.labels[index][0].strip("'").removeprefix("artist:"))
        if not name or len(name) > 110 or re.search(r"[,{}<>]|::", name) or name.casefold() in seen:
            continue
        seen.add(name.casefold())
        prob = float(scores[index])
        rank = len(ranked) + 1
        # Keep starter weights independent of classifier confidence.
        weight = (1.0, .78, .62)[rank-1] if rank<=3 else 1.0
        ranked.append((int(index), dict(tag="artist:" + name, source="Kaloscope 2.0",
                      evidence=f"第 {rank} 位 · 分类分数 {prob:.2%}", score=round(prob, 7),
                      model_fit=f"建议初始权重 {weight:.2f}", weight=round(weight, 2))))
        if len(ranked) >= max(3, min(count, 10)):
            break
    if len(ranked) < 3:
        raise RuntimeError("画师映射不足三项")
    return ranked


COUNT = re.compile(r"^(?:\d+\+?\s*(?:girls?|boys?|others?)|solo|multiple girls|multiple boys|no humans)$")
CLOTHES = re.compile(r"\b(?:dress|sleeves?|skirts?|shirt|clothes|clothing|uniform|jacket|coat|kimono|swimsuit|shoes|"
                     r"boots|veil|ribbon|necklace|gloves|pants|shorts|hoodie|hat|socks|thighhighs|sweater|blouse|bow|armor)\b")
LIGHT = re.compile(r"\b(?:lighting|backlighting|backlight|shadow|shadows|sunlight|light rays|rim light|bloom|glow|"
                   r"depth of field|bokeh|palette|colorful|monochrome|contrast|light particles|soft focus|reflection|watercolor)\b")
EXCLUDE = {"signature", "watermark", "username", "artist name", "sample watermark", "copyright name", "web address"}


def contents(model, scores, threshold):
    groups = {"subject": [], "character": [], "clothing": [], "details": []}
    for i in np.argsort(-scores, kind="stable"):
        score = float(scores[i])
        if score < threshold:
            break
        name, cat = model.labels[i]
        tag = clean(name)
        if cat not in (0, 4) or tag in EXCLUDE or not tag or re.search(r"[,{}<>]|::", tag):
            continue
        key = ("character" if cat == 4 else "subject" if COUNT.search(tag) else
               "clothing" if CLOTHES.search(tag) else "details")
        if len(groups[key]) < (4 if key in ("subject", "character") else 20):
            groups[key].append(dict(tag=tag, category="character" if cat == 4 else "general", score=round(score, 5)))
    return groups


def ordered(groups, count):
    # Reserve space for a detected character and attire even with a small top_k.
    lead = groups["subject"][:1] + groups["character"][:1] + groups["clothing"][:1]
    rest = sorted((item for group in groups.values() for item in group if item not in lead),
                  key=lambda item: -item["score"])
    return (lead + rest)[:count]


def compose(model, raw, top_k, threshold, target, refiner, candidate_count=3):
    scores, style, hit = parallel(model, raw)
    groups = contents(model, scores, threshold)
    ranked = [row for _,row in top_artists(model.aux, style, candidate_count)]
    artists = ranked[:3]
    candidates = [dict(tag=a["tag"], score=a["score"], source=a["source"], evidence=a["evidence"],
                       model_fit="待参考图交叉验证") for a in ranked]
    tags = ordered(groups, top_k)
    fixed = [row["tag"] for key in ("subject", "character", "clothing") for row in groups[key]]
    base = list(dict.fromkeys(fixed + [row["tag"] for row in groups["details"][:18]]))
    used = []
    tokens = 0
    if refiner == "tipo" and model.tipo is not None:
        names = ", ".join(a["tag"][7:] for a in artists)
        characters = [item["tag"] for item in groups["character"]]
        prefix = "artist: " + names + "\n"
        if characters:
            prefix += "characters: " + ", ".join(characters) + "\n"
        seed = [x for x in base if x not in characters][:10]
        prefix += "target: <|long|>\ntag: " + ", ".join(seed)
        extra, tokens = model.tipo.expand(prefix)
        # Only reorder confirmed tags or add visually supported light/material details.
        evidence = {clean(model.labels[i][0]).casefold(): float(scores[i])
                    for i in np.flatnonzero(scores >= .06) if model.labels[i][1] == 0}
        for piece in extra.split(","):
            tag = clean(piece).casefold()
            if tag in used or tag in fixed or len(tag) > 80 or re.search(r"[:{}<>\[\]]", tag):
                continue
            if tag in base or (LIGHT.search(tag) and evidence.get(tag, 0) >= .06):
                used.append(tag)
        mode = "tipo"
        note = f"TIPO-500M 本地整理 · 采用 {len(used)} 项排序或补充。锁定已识别主体、角色和穿着。"
    else:
        mode = "vlm"
        note = "请在工坊使用主模型结合原图核对光影、细节和画师权重。"
    scene = ", ".join(dict.fromkeys(fixed + used + base))
    weighted = ", ".join(f"{artist['weight']:.2f}::{artist['tag']}::" for artist in artists)
    prompt = ", ".join(part for part in [weighted, scene] if part)
    return dict(model=model.spec.repo, revision=model.spec.rev, target_nai_model=target,
                artist_model=model.aux.spec.repo, tags=tags, artists=artists, artist_candidates=candidates, cache_hit=hit,
                prompt=prompt, artist_prompt=weighted, pipeline=dict(mode=mode, scene=scene,
                prompt=prompt, note=note, completion_tokens=tokens, accepted=used),
                groups={key: group for key, group in groups.items() if key != "details"})


def appearance(raw):
    # Called only after decoding and size validation by both visual models.
    with Image.open(io.BytesIO(raw)) as src:
        small = ImageOps.exif_transpose(src).convert("RGBA").resize((192, 192), Image.Resampling.LANCZOS)
        base = Image.new("RGB", small.size, "white")
        base.paste(small, mask=small.getchannel("A"))
    pixels = np.asarray(base, dtype=np.float32) / 255
    luma = pixels @ np.array([.2126, .7152, .0722], dtype=np.float32)
    peak = pixels.max(axis=2)
    saturation = (peak - pixels.min(axis=2)) / np.maximum(peak, .001)
    return dict(亮度=float(luma.mean()), 对比度=float(luma.std()), 饱和度=float(saturation.mean()),
                边缘强度=float((np.abs(np.diff(luma, axis=0)).mean() + np.abs(np.diff(luma, axis=1)).mean()) / 2))


def compare(model, reference, generated):
    original, style, _ = parallel(model, reference)
    test, other, _ = parallel(model, generated)
    anchors = top_artists(model.aux, style)
    current = top_artists(model.aux, other)
    changes = [dict(tag=a["tag"], reference=a["score"], generated=round(float(other[i]), 7)) for i,a in anchors]
    def lost(a, b):
        return [clean(model.labels[i][0]) for i in np.argsort(b-a, kind="stable")
                if model.labels[i][1] in (0, 4) and a[i] >= .45 and b[i] < .25][:8]
    missing, extra = lost(original, test), lost(test, original)
    before, after = appearance(reference), appearance(generated)
    delta = {k: round(100 * (after[k]-before[k]), 2) for k in before}
    summary = [
        "画师分类分数（原图 → 测图）",
        *[f"{r['tag']}  {r['reference']:.2%} → {r['generated']:.2%}" for r in changes],
        "测图前三 · " + "、".join(a["tag"][7:] for _,a in current),
        "全图变化（百分制差值） · " + "，".join(f"{k} {v:+.2f}" for k,v in delta.items()),
        "Camie 减弱 · " + ("、".join(missing) or "无明显变化"),
        "Camie 增强 · " + ("、".join(extra) or "无明显变化"),
        "画师分数仅反映分类倾向。画面主题不同可能影响亮度与标签。"
    ]
    return dict(summary="\n".join(summary), artists=changes, generated_top3=[a for _,a in current],
                missing=missing, added=extra, visual_delta=delta)
