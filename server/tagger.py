"""Serial CPU taggers. Store only score vectors on disk."""
import csv
import hashlib
import io
import json
import os
import sqlite3
from pathlib import Path
from typing import NamedTuple

import composer
import numpy as np
from PIL import Image, ImageOps, UnidentifiedImageError


class Spec(NamedTuple):
    repo: str
    rev: str
    sha256: str = ""
    weights: str = "model.onnx"
    metadata: str = "selected_tags.csv"


KALOSCOPE = Spec("DraconicDragon/Kaloscope-onnx", "85212110cdf009f73916336ba1817c78badfff18",
                 "b50ab39b8986a2da9c4070226fb7f1009a34896ddf3c316156a84c64b0433219",
                 "v2.0/kaloscope_2-0.onnx", "v2.0/class_mapping.csv")
TIPO = Spec("KBlueLeaf/TIPO-500M", "fc01db831acbc88b869058c7581cfe2d6734472c",
            "9c711f55fa47e59523e073936b3a81876403d0f227b345f15cf7aabe31dd0614",
            "TIPO-500M_epoch5-F16.gguf", "")
DUAL = "camie-v2+kaloscope-v2"
MODELS = {
    "wd-v3": Spec("SmilingWolf/wd-swinv2-tagger-v3", "c4fd4de4acc1e88e4ae46db77397d8883f608ab1"),
    "wd14-v2": Spec("SmilingWolf/wd-v1-4-swinv2-tagger-v2",
        "cdb0c7fdc70646f0af29c6f80f8df564344a69b6",
        "04ec04fdf7db74b4fed7f4b52f52e04dec4dbad9e4d88d2d178f334079a29fde"),
    "wd14-convnextv2-v2": Spec("SmilingWolf/wd-v1-4-convnextv2-tagger-v2",
        "dbd4dbe553ee51feb3bc745b614fb762080e3912",
        "e91daa19cd9e8725125b7d70702d1560855fb687f8d8c4218eddaa821f41834a"),
    "wd14-moat-v2": Spec("SmilingWolf/wd-v1-4-moat-tagger-v2",
        "8452cddf280b952281b6e102411c50e981cb2908",
        "b8cef913be4c9e8d93f9f903e74271416502ce0b4b04df0ff1e2f00df488aa03"),
    "wd14-vit-v2": Spec("SmilingWolf/wd-v1-4-vit-tagger-v2",
        "1f3f3e8ae769634e31e1ef696df11ec37493e4f2",
        "8a21cadd1f88a095094cafbffe3028c3cc3d97f4d58c54344c5994bcf48e24ac"),
    "wd14-convnext-v2": Spec("SmilingWolf/wd-v1-4-convnext-tagger-v2",
        "4b34d1b07bdd8e95494072648960b8a6adcbc0ff",
        "71f06ecb7b9df81d8f271da4d43997ea2ed363cdac29aa64fcb256c9631e656a"),
    "camie-v2": Spec("Camais03/camie-tagger-v2",
        "7d40c1b85b86ab4f607b2caf26b1b50c99db743e",
        "ab0aaf253e3d546090001bec9bebc776c354ab6800f442ab9167af87b4a953ac",
        "camie-tagger-v2.onnx", "camie-tagger-v2-metadata.json"),
}


def profile(value):
    if value in (DUAL, DUAL + "+tipo"):
        return (MODELS["camie-v2"], KALOSCOPE)
    keys = value.strip().split("+")
    if len(keys) > 2 or keys[0] not in MODELS or (len(keys) == 2 and
            (keys[0] == "camie-v2" or keys[1] != "camie-v2")):
        raise ValueError("无效的 WUJIE_MODEL，例：wd14-v2+camie-v2")
    return tuple(MODELS[k] for k in keys)


PROFILE = os.getenv("WUJIE_MODEL", "wd-v3")
ACTIVE = profile(PROFILE)
PAIRED = KALOSCOPE in ACTIVE
WITH_TIPO = PROFILE == DUAL + "+tipo"
REPO, REV = ACTIVE[0].repo, ACTIVE[0].rev
MIRROR = os.environ.get("HF_ENDPOINT", "https://hf-mirror.com").rstrip("/")
STATE = Path(os.environ.get("WUJIE_STATE", Path(__file__).parent / ".state"))
MAX_BYTES = 8 * 1024 * 1024
MAX_PIXELS = 20_000_000
CATEGORIES = {0: "general", 4: "character", 9: "rating"}


def digest(path):
    result = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            result.update(chunk)
    return result.hexdigest()


def model_files(spec):
    from huggingface_hub import hf_hub_download
    options = dict(repo_id=spec.repo, revision=spec.rev, cache_dir=str(STATE / "models"), endpoint=MIRROR)
    paths = []
    for name in filter(None, (spec.weights, spec.metadata)):
        try:
            path = hf_hub_download(filename=name, local_files_only=True, **options)
        except FileNotFoundError:
            path = hf_hub_download(filename=name, **options)
        paths.append(Path(path))
    if spec.sha256 and digest(paths[0]) != spec.sha256:
        raise ValueError("模型权重 SHA-256 不匹配：" + spec.repo)
    return paths


def camie_labels(path):
    data = json.loads(path.read_bytes())
    dataset = data["dataset_info"]
    mapping = dataset["tag_mapping"]
    categories = mapping["tag_to_category"]
    kind = {"general": 0, "artist": 1, "character": 4, "rating": 9}
    labels = []
    for i in range(int(dataset["total_tags"])):
        name = mapping["idx_to_tag"][str(i)]
        labels.append((name, kind.get(categories.get(name, "").lower(), -1)))
    if not any(cat == 1 for _, cat in labels):
        raise ValueError("Camie 标签表缺少画师分类")
    return labels, int(data["model_info"]["img_size"])


def kaloscope_labels(path):
    # The exported head and CSV must agree. Never shift indexes for a blank/unknown entry.
    rows = {}
    with path.open(encoding="utf-8-sig", newline="") as stream:
        for row in csv.DictReader(stream):
            index = int(row["class_id"])
            if index in rows:
                raise ValueError("Kaloscope 画师编号重复")
            name = row["class_name"].strip().strip("'")
            valid = name.casefold() not in {"", "unknown", "other", "unknown_artist", "anonymous", "null"}
            rows[index] = (name, 1 if valid else -1)
    if not rows or set(rows) != set(range(len(rows))):
        raise ValueError("Kaloscope 画师编号不连续")
    return [rows[i] for i in range(len(rows))]


class Tagger:
    def __init__(self, spec=None):
        import onnxruntime as ort
        self.spec = spec or ACTIVE[0]
        self.camie = self.spec == MODELS["camie-v2"]
        self.kalo = self.spec == KALOSCOPE
        model, labels = model_files(self.spec)
        self.model_bytes = model.stat().st_size
        if self.kalo:
            self.labels, self.size = kaloscope_labels(labels), 448
        elif self.camie:
            self.labels, self.size = camie_labels(labels)
        else:
            with labels.open(encoding="utf-8-sig", newline="") as stream:
                self.labels = [(r["name"], int(r["category"])) for r in csv.DictReader(stream)]
        self.artist_indices = np.array([i for i, (_, cat) in enumerate(self.labels) if cat == 1], dtype=np.int32)
        opts = ort.SessionOptions()
        opts.intra_op_num_threads = 1 if PAIRED else 2
        opts.inter_op_num_threads = 1
        opts.execution_mode = ort.ExecutionMode.ORT_SEQUENTIAL
        self.session = ort.InferenceSession(str(model), sess_options=opts, providers=["CPUExecutionProvider"])
        inp = self.session.get_inputs()[0]
        if not self.camie and not self.kalo:
            self.size = int(inp.shape[1])
        expected = [3, self.size, self.size] if self.camie or self.kalo else [self.size, self.size, 3]
        if len(inp.shape) != 4 or any(isinstance(a, int) and a != b for a, b in zip(inp.shape[1:], expected)):
            raise ValueError("模型输入与预处理不匹配")
        self.input_name = inp.name
        outputs = self.session.get_outputs()
        out = outputs[1] if self.camie and len(outputs) > 1 else outputs[0]
        self.output_name = out.name
        if isinstance(out.shape[-1], int) and out.shape[-1] != len(self.labels):
            raise ValueError("模型与标签表的维度不匹配")
        method = "kaloscope-v2-bicubic-v1" if self.kalo else "camie-rgb-v1" if self.camie else "bgr-white-v1"
        self.prefix = f"{self.spec.rev}:{digest(labels)}:{method}:"
        self.db = STATE / "scores.sqlite3"
        with sqlite3.connect(self.db) as con:
            con.execute("CREATE TABLE IF NOT EXISTS scores (key TEXT PRIMARY KEY, value BLOB NOT NULL, used INTEGER NOT NULL)")
        self.tipo = None
        self.aux = Tagger(ACTIVE[1]) if spec is None and len(ACTIVE) == 2 else None
        if spec is None and WITH_TIPO:
            self.tipo = composer.Tipo(model_files(TIPO)[0])

    def scores(self, raw):
        # Re-encodings with the same normalized input may share inference. Never
        # substitute scores for another image solely because it looks similar.
        tensor = prepare_image(raw, self.size, self.camie, self.kalo)
        key = self.prefix + "tensor:" + hashlib.sha256(tensor.tobytes()).hexdigest()
        with sqlite3.connect(self.db) as con:
            row = con.execute("SELECT value FROM scores WHERE key=?", (key,)).fetchone()
            if row and len(row[0]) == len(self.labels) * 4:
                con.execute("UPDATE scores SET used=strftime('%s','now') WHERE key=?", (key,))
                return np.frombuffer(row[0], dtype="<f4"), True
        scores = np.asarray(self.session.run([self.output_name], {self.input_name: tensor})[0][0], dtype="<f4")
        if scores.shape != (len(self.labels),) or not np.isfinite(scores).all():
            raise RuntimeError("模型返回了无效分数")
        if self.kalo:
            scores = np.exp(scores - scores.max())
            scores /= scores.sum()
        elif self.camie:
            scores = 1.0 / (1.0 + np.exp(-np.clip(scores, -80, 80)))
        with sqlite3.connect(self.db) as con:
            con.execute("INSERT OR REPLACE INTO scores VALUES(?,?,strftime('%s','now'))", (key, scores.tobytes()))
            con.execute("DELETE FROM scores WHERE key IN (SELECT key FROM scores ORDER BY used DESC,rowid DESC LIMIT -1 OFFSET 128)")
        return scores, False


def inventory(model, status):
    """List the active session plus installed weights, without opening other ONNX sessions."""
    sessions = (model, getattr(model, "aux", None))
    items = []
    for spec, session in zip(ACTIVE, sessions):
        row = dict(name=spec.repo, source="ONNX", revision=spec.rev, state=status)
        if session is not None:
            count = len(getattr(session, "artist_indices", []))
            row.update(input_size=session.size, label_count=len(session.labels),
                       bytes=session.model_bytes, provider=session.session.get_providers()[0],
                       artist_label_count=count, source=f"ONNX · {count} 个画师标签")
        items.append(row)
    active_paths = {(spec.repo, spec.rev, spec.weights): row for spec, row in zip(ACTIVE, items)}
    notices = []
    if PAIRED:
        items[0]["source"] = "Camie v2 · 主体、角色、服饰"
        items[1]["source"] = "Kaloscope 2.0 · 画师风格 Top 3"
        if WITH_TIPO:
            notices.append("TIPO-500M · 本地整理提示词" + (" · 已就绪" if model is not None else " · " + status))
        else:
            notices.append("提示词由 App 主模型结合原图精修。")
    cache = STATE / "models"
    roots = [(cache, "ONNX · 服务缓存")]
    extra = os.getenv("WUJIE_ONNX_DIR", "").strip()
    if extra:
        local = Path(extra)
        if not local.is_absolute() or local == Path("/") or not local.is_dir():
            notices.append("自定义 ONNX 目录不存在或不可访问，请检查 WUJIE_ONNX_DIR。")
        elif local.resolve() != cache.resolve():
            roots.append((local, "ONNX · 自定义目录"))
    seen = set()
    for root, source in roots:
        if not root.is_dir():
            continue
        base = root.resolve()
        def unreadable(_):
            notices.append(source + " 中有目录无法读取。")

        for folder, dirs, files in os.walk(root, onerror=unreadable, followlinks=False):
            directory = Path(folder)
            parts = directory.relative_to(root).parts
            dirs[:] = sorted(d for d in dirs if not d.startswith(".") and d != "blobs")
            if len(parts) >= 8:
                dirs.clear()
            for filename in sorted(files):
                if not filename.lower().endswith(".onnx") or filename.startswith("."):
                    continue
                path = directory / filename
                try:
                    real = path.resolve(strict=True)
                    if not real.is_relative_to(base) or not real.is_file() or real in seen:
                        continue
                    size = real.stat().st_size
                except (RuntimeError, OSError):
                    unreadable(None)
                    continue
                if size == 0:
                    continue
                name = path.relative_to(root).as_posix()
                revision = None
                if len(parts) >= 3 and parts[0].startswith("models--") and parts[1] == "snapshots":
                    repo = parts[0][8:].replace("--", "/")
                    revision = parts[2]
                    active = active_paths.get((repo, revision, "/".join([*parts[3:], filename])))
                    if active is not None:
                        active.setdefault("bytes", size)
                        seen.add(real)
                        continue
                    name = repo if len(parts) == 3 and filename in ("model.onnx", "camie-tagger-v2.onnx") else "/".join([repo, *parts[3:], filename])
                seen.add(real)
                label_names = ("camie-tagger-v2-metadata.json",) if filename == "camie-tagger-v2.onnx" else (
                    "selected_tags.csv", "labels.csv", "labels.json")
                if filename == "kaloscope_2-0.onnx":
                    label_names = ("class_mapping.csv",)
                labels = any((directory / label).is_file() for label in label_names)
                items.append(dict(name=name, source=source, revision=revision, bytes=size,
                                  state="downloaded" if labels else "incomplete"))
                if len(items) >= 100:
                    notices.append("最多显示 100 项。")
                    return items, sorted(set(notices))
    return items, sorted(set(notices))


def prepare_image(raw, size, camie=False, kalo=False):
    try:
        with Image.open(io.BytesIO(raw)) as src:
            if src.format not in {"PNG", "JPEG", "WEBP"} or src.width * src.height > MAX_PIXELS:
                raise ValueError("请选择 2000 万像素以内的 JPG、PNG 或 WebP")
            im = ImageOps.exif_transpose(src).convert("RGBA")
            base = Image.new("RGB", im.size, "white")
            base.paste(im, mask=im.getchannel("A"))
        side = max(base.size)
        if camie or kalo:
            if kalo:
                # Crop first so even a very wide panorama stays bounded in memory.
                canvas = ImageOps.fit(base, (size, size), method=Image.Resampling.BICUBIC)
            else:
                scaled = tuple(max(1, int(x * size / side)) for x in base.size)
                canvas = Image.new("RGB", (size, size), (124, 116, 104))
                canvas.paste(base.resize(scaled, Image.Resampling.LANCZOS), tuple((size-x)//2 for x in scaled))
            rgb = np.asarray(canvas, dtype=np.float32) / 255.0
            rgb -= np.array([0.485, 0.456, 0.406], dtype=np.float32)
            rgb /= np.array([0.229, 0.224, 0.225], dtype=np.float32)
            return np.ascontiguousarray(rgb.transpose(2, 0, 1)[None])
        # Scale the image before padding to avoid allocating a huge square for a panorama.
        scaled = tuple(max(1, round(x * size / side)) for x in base.size)
        canvas = Image.new("RGB", (size, size), "white")
        canvas.paste(base.resize(scaled, Image.Resampling.BICUBIC), tuple((size - x) // 2 for x in scaled))
        return np.ascontiguousarray(np.asarray(canvas, dtype=np.float32)[None, :, :, ::-1])
    except (UnidentifiedImageError, OSError, Image.DecompressionBombError) as exc:
        raise ValueError("图片无效、损坏或过大") from exc


STYLE_HINTS = {"watercolor": "水彩", "ink painting": "水墨", "chibi": "Q版", "horror (theme)": "恐怖",
               "pastel colors": "柔", "high contrast": "光影", "retro artstyle": "年代"}


def artist_candidates(model, scores, cutoff, limit):
    indices = getattr(model, "artist_indices", ())
    if not len(indices):
        return []
    candidates = []
    seen = set()
    for idx in indices[np.argsort(-scores[indices], kind="stable")]:
        score = float(scores[idx])
        if score < cutoff:
            break
        name = model.labels[idx][0].removeprefix("artist:").replace("_", " ").strip()
        if not name or name.casefold() in seen:
            continue
        seen.add(name.casefold())
        candidates.append(dict(tag="artist:" + name, score=round(score, 6),
                               evidence=f"画师标签得分 {score:.2%}", source=model.spec.repo,
                               model_fit="风格候选，非作者认定"))
        if len(candidates) >= limit:
            break
    return candidates


def predict(model, raw, top_k, threshold, target, library, artist_threshold=.10, artist_top_k=5, refiner="tipo", candidate_count=3):
    if getattr(getattr(model, "aux", None), "spec", None) == KALOSCOPE:
        return composer.compose(model, raw, top_k, threshold, target, refiner, candidate_count, artist_threshold)
    scores, hit = model.scores(raw)
    tags = []
    hints = {}
    for i in np.argsort(-scores, kind="stable"):
        score = float(scores[i])
        if score < threshold:
            break
        name, category = model.labels[i]
        if category not in (0, 4):
            continue
        name = name.replace("_", " ") if len(name) > 3 else name
        if len(tags) < top_k:
            tags.append(dict(tag=name, category=CATEGORIES[category], score=round(score, 5)))
        if category == 0:
            for style, keyword in STYLE_HINTS.items():
                if name == style or name.startswith(style + " ("):
                    hints[keyword] = name
    artist_model = getattr(model, "aux", None) or model
    artist_scores = scores
    if artist_model is not model:
        artist_scores, aux_hit = artist_model.scores(raw)
        hit = hit and aux_hit
    ranked = artist_candidates(artist_model, artist_scores, artist_threshold, max(artist_top_k, candidate_count))
    artists = ranked[:artist_top_k]
    # Do not pass style-library matches off as model predictions.
    for entry in (() if artists else library):
        match = next((tag for word, tag in hints.items() if word in entry["group"] + entry["note"]), None)
        if match:
            artists.append(dict(tag=entry["tag"], evidence=match, source="内置画风蒸馏器/" + entry["id"],
                                model_fit="适配未验证"))
        if len(artists) >= min(3, artist_top_k):
            break
    return dict(model=REPO, revision=REV, target_nai_model=target,
                artist_model=artist_model.spec.repo if len(getattr(artist_model, "artist_indices", [])) else None,
                tags=tags, artists=artists, artist_candidates=ranked[:candidate_count], cache_hit=hit,
                prompt=", ".join(t["tag"] for t in tags), artist_prompt=", ".join(a["tag"] for a in artists))


if __name__ == "__main__":
    for spec in ACTIVE:
        print(*model_files(spec), sep="\n")
    if WITH_TIPO:
        from llama_cpp import Llama
        print(*model_files(TIPO), sep="\n")
