"""Build a compact, offline label index. No model weights, images, user prompts or code."""
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import csv
import hashlib
import io
import json
import re
import time
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
KALO = "https://huggingface.co/DraconicDragon/Kaloscope-onnx/resolve/85212110cdf009f73916336ba1817c78badfff18/v2.0/class_mapping.csv"
WD = "https://huggingface.co/SmilingWolf/wd-v1-4-swinv2-tagger-v2/resolve/cdb0c7fdc70646f0af29c6f80f8df564344a69b6/selected_tags.csv"
PAGES = "https://t-hino66.github.io/novelai-v4.5-dictionary/"
RELEASE = "https://github.com/t-hino66/novelai-v4.5-dictionary/releases/download/data-snapshot/"
EXCLUDE = {"", "unknown", "other", "unknown_artist", "anonymous", "null"}

def get(url, limit, attempts=3):
    for i in range(attempts):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "WujieAtelier-index/2.1"})
            with urllib.request.urlopen(req, timeout=32) as stream:
                if not stream.geturl().startswith("https://"):
                    raise ValueError("Unexpected redirect")
                raw = stream.read(limit + 1)
            if not 100 < len(raw) <= limit:
                raise ValueError("Invalid asset size")
            return raw
        except Exception:
            if i+1 == attempts:
                raise
            time.sleep(2 + i)

def key(s):
    return " ".join(s.strip().lower().replace("_", " ").split())

def labels():
    index = {}
    for url in [KALO, WD]:
        data = get(url, 8_000_000)
        print("metadata", url.rsplit("/",1)[-1], hashlib.sha256(data).hexdigest())
        for row in csv.DictReader(io.StringIO(data.decode("utf-8-sig"))):
            if url == KALO:
                raw = row["class_name"].strip().strip("'")
                if raw.lower() in EXCLUDE:
                    continue
                kind = "artist"
            else:
                kind = {"0":"tag","4":"character"}.get(row["category"])
                if not kind:
                    continue
                raw = row["name"]
            tag = key(raw)
            if kind == "artist" and tag.startswith("artist:"):
                tag = tag[7:].strip()
            if not tag or len(tag) > 110 or re.search(r"[\x00-\x1f<>,{}]|::|https?://",tag):
                continue
            index[kind,tag] = None
    assert sum(k=="artist" for k,t in index) > 1000
    assert sum(k=="tag" for k,t in index) > 3000
    return index

def counts(version):
    # Only intersect positive tag frequencies with labels in the two licensed tables.
    # Never pull works, full prompts, translations or any image archives.
    f = "novelai_v"+version+"_tag_dictionary.csv"
    for url in (RELEASE+f, PAGES+("tags.json" if version=="4_5" else "v5_tags.json")):
        try:
            raw = get(url, 160_000_000, 1)
            rows = csv.DictReader(io.StringIO(raw.decode("utf-8-sig"))) if url.endswith(".csv") else json.loads(raw)
            if isinstance(rows,dict):
                rows = rows["tags"]
            result = {}
            for row in rows:
                name = key(row["tag"])
                n = int(row.get("nai_image_count") or row.get("image_count") or 0)
                if name and 0 < n < 100_000_000:
                    result[name] = max(n,result.get(name,0))
            if len(result) < 50:
                raise ValueError("Insufficient observations")
            print("statistics", version, len(result), hashlib.sha256(raw).hexdigest())
            return result
        except Exception as error:
            print("optional aggregate unavailable", url.rsplit("/",1)[-1], type(error).__name__)
    return {}

def main():
    with ThreadPoolExecutor(max_workers=3) as pool:
        a, b = [pool.submit(counts,v) for v in ("4_5","5")]
        index = labels()
        v45,v5 = a.result(), b.result()
    summary = Counter()
    rows = []
    for kind,tag in sorted(index):
        label = ("artist:" if kind=="artist" else "")+tag
        x,y = v45.get(label,0), v5.get(label,0)
        summary[kind] += 1
        summary["seen45"] += int(x>0)
        summary["seen5"] += int(y>0)
        rows.append(f"{kind}\t{label}\t{x}\t{y}\n")
    target = ROOT/"App/NAICatalog.tsv"
    target.write_text("".join(rows), encoding="utf-8")
    print("catalog summary",dict(summary), hashlib.sha256(target.read_bytes()).hexdigest())

if __name__ == "__main__":
    main()
