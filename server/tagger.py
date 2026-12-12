"""Single-session CPU tagger. Store only score vectors on disk."""
import csv
import hashlib
import io
import json
import os
import sqlite3
from pathlib import Path

import numpy as np
from PIL import Image, ImageOps, UnidentifiedImageError

REPO = "SmilingWolf/wd-swinv2-tagger-v3"
REV = "c4fd4de4acc1e88e4ae46db77397d8883f608ab1"
MIRROR = os.environ.get("HF_ENDPOINT", "https://hf-mirror.com").rstrip("/")
STATE = Path(os.environ.get("WUJIE_STATE", Path(__file__).parent / ".state"))
MAX_BYTES = 8 * 1024 * 1024
MAX_PIXELS = 20_000_000
CATEGORIES = {0: "general", 4: "character", 9: "rating"}


def model_files():
    from huggingface_hub import hf_hub_download
    options = dict(repo_id=REPO, revision=REV, cache_dir=str(STATE / "models"), endpoint=MIRROR)
    paths = []
    for name in ("model.onnx", "selected_tags.csv"):
        try:
            path = hf_hub_download(filename=name, local_files_only=True, **options)
        except FileNotFoundError:
            path = hf_hub_download(filename=name, **options)
        paths.append(Path(path))
    return paths


class Tagger:
    def __init__(self):
        import onnxruntime as ort
        model, labels = model_files()
        self.model_bytes = model.stat().st_size
        with labels.open(encoding="utf-8-sig", newline="") as stream:
            self.labels = [(r["name"], int(r["category"])) for r in csv.DictReader(stream)]
        opts = ort.SessionOptions()
        opts.intra_op_num_threads = 2
        opts.inter_op_num_threads = 1
        opts.execution_mode = ort.ExecutionMode.ORT_SEQUENTIAL
        self.session = ort.InferenceSession(str(model), sess_options=opts, providers=["CPUExecutionProvider"])
        inp = self.session.get_inputs()[0]
        self.size = int(inp.shape[1])
        self.input_name = inp.name
        self.output_name = self.session.get_outputs()[0].name
        if int(self.session.get_outputs()[0].shape[-1]) != len(self.labels):
            raise ValueError("模型与标签表的维度不匹配")
        self.prefix = REV + ":" + hashlib.sha256(labels.read_bytes()).hexdigest() + ":bgr-white-v1:"
        self.db = STATE / "scores.sqlite3"
        with sqlite3.connect(self.db) as con:
            con.execute("CREATE TABLE IF NOT EXISTS scores (key TEXT PRIMARY KEY, value BLOB NOT NULL, used INTEGER NOT NULL)")

    def scores(self, raw):
        key = self.prefix + hashlib.sha256(raw).hexdigest()
        with sqlite3.connect(self.db) as con:
            row = con.execute("SELECT value FROM scores WHERE key=?", (key,)).fetchone()
            if row and len(row[0]) == len(self.labels) * 4:
                con.execute("UPDATE scores SET used=strftime('%s','now') WHERE key=?", (key,))
                return np.frombuffer(row[0], dtype="<f4"), True
        tensor = prepare_image(raw, self.size)
        scores = np.asarray(self.session.run([self.output_name], {self.input_name: tensor})[0][0], dtype="<f4")
        if scores.shape != (len(self.labels),) or not np.isfinite(scores).all():
            raise RuntimeError("模型返回了无效分数")
        with sqlite3.connect(self.db) as con:
            con.execute("INSERT OR REPLACE INTO scores VALUES(?,?,strftime('%s','now'))", (key, scores.tobytes()))
            con.execute("DELETE FROM scores WHERE key IN (SELECT key FROM scores ORDER BY used DESC,rowid DESC LIMIT -1 OFFSET 128)")
        return scores, False


def inventory(model, status):
    """List the active session plus installed weights, without opening other ONNX sessions."""
    active = dict(name=REPO, source="ONNX", revision=REV, state=status)
    if model is not None:
        active.update(input_size=model.size, label_count=len(model.labels),
                      bytes=model.model_bytes, provider=model.session.get_providers()[0])
    items = [active]
    notices = []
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
                    if repo == REPO and revision == REV and len(parts) == 3 and filename == "model.onnx":
                        active.setdefault("bytes", size)
                        seen.add(real)
                        continue
                    name = repo if len(parts) == 3 and filename == "model.onnx" else "/".join([repo, *parts[3:], filename])
                seen.add(real)
                labels = any((directory / label).is_file() for label in ("selected_tags.csv", "labels.csv", "labels.json"))
                items.append(dict(name=name, source=source, revision=revision, bytes=size,
                                  state="downloaded" if labels else "incomplete"))
                if len(items) >= 100:
                    notices.append("最多显示 100 项。")
                    return items, sorted(set(notices))
    return items, sorted(set(notices))


def prepare_image(raw, size):
    try:
        with Image.open(io.BytesIO(raw)) as src:
            if src.format not in {"PNG", "JPEG", "WEBP"} or src.width * src.height > MAX_PIXELS:
                raise ValueError("请选择 2000 万像素以内的 JPG、PNG 或 WebP")
            im = ImageOps.exif_transpose(src).convert("RGBA")
            base = Image.new("RGB", im.size, "white")
            base.paste(im, mask=im.getchannel("A"))
        side = max(base.size)
        # Scale the image before padding to avoid allocating a huge square for a panorama.
        scaled = tuple(max(1, round(x * size / side)) for x in base.size)
        canvas = Image.new("RGB", (size, size), "white")
        canvas.paste(base.resize(scaled, Image.Resampling.BICUBIC), tuple((size - x) // 2 for x in scaled))
        return np.ascontiguousarray(np.asarray(canvas, dtype=np.float32)[None, :, :, ::-1])
    except (UnidentifiedImageError, OSError, Image.DecompressionBombError) as exc:
        raise ValueError("图片无效、损坏或过大") from exc


STYLE_HINTS = {"watercolor": "水彩", "ink painting": "水墨", "chibi": "Q版", "horror (theme)": "恐怖",
               "pastel colors": "柔", "high contrast": "光影", "retro artstyle": "年代"}


def predict(model, raw, top_k, threshold, target, library):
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
    artists = []
    for entry in library:
        match = next((tag for word, tag in hints.items() if word in entry["group"] + entry["note"]), None)
        if match:
            artists.append(dict(tag=entry["tag"], evidence=match, source="内置画风蒸馏器/" + entry["id"],
                                model_fit="适配未验证"))
        if len(artists) == 3:
            break
    return dict(model=REPO, revision=REV, target_nai_model=target, tags=tags, artists=artists, cache_hit=hit,
                prompt=", ".join(t["tag"] for t in tags), artist_prompt=", ".join(a["tag"] for a in artists))


if __name__ == "__main__":
    print(*model_files(), sep="\n")
