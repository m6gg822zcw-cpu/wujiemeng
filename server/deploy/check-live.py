"""Exercise a deployed service with real weights and the supplied illustration."""
import json
import os
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

base = os.getenv("WUJIE_TEST_URL", "http://127.0.0.1:8765")
token = os.environ["WUJIE_TOKEN"]
def call(path, body=None):
    request = urllib.request.Request(base + path, data=body, headers={"Authorization":"Bearer "+token, "Content-Type":"image/jpeg"})
    with urllib.request.urlopen(request, timeout=120) as response:
        return json.load(response)

deadline = time.monotonic() + 600
while time.monotonic() < deadline:
    try:
        health = call("/health")
    except (urllib.error.URLError, ConnectionError):
        time.sleep(2)
        continue
    if health["status"] == "ready":
        break
    if health["status"] == "error":
        raise RuntimeError(health["detail"])
    time.sleep(3)
else:
    raise RuntimeError("等待模型就绪超时")
models = call("/health?inventory=true")["models"]
active = models[0]
assert active["state"] == "ready" and active["name"] == health["model"]
assert active["revision"] == health["revision"] and active["bytes"] > 0
assert active["input_size"] > 0 and active["label_count"] > 0
assert active["provider"] == "CPUExecutionProvider"
if "WUJIE_MODEL" in os.environ:
    if not Path(__file__).with_name("tagger.py").is_file():
        sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    from tagger import ACTIVE
    ready = [m for m in models if m["state"] == "ready"]
    assert [(m["name"], m["revision"]) for m in ready] == [(s.repo, s.rev) for s in ACTIVE]
    for row in ready:
        assert row["provider"] == "CPUExecutionProvider"
        if row["name"] == "Camais03/camie-tagger-v2":
            assert row["artist_label_count"] > 0
            print(json.dumps(row))
        elif row["name"].startswith("SmilingWolf/wd-v1-4-"):
            print("WD14 artist labels:", row["artist_label_count"])
print(json.dumps(active))
image = Path(sys.argv[1]).read_bytes()
a = call("/api/predict?top_k=10&threshold=0.35&target_nai_model=nai-diffusion-5-full", image)
b = call("/api/predict?top_k=3&threshold=0.40&target_nai_model=nai-diffusion-4-5-full", image)
assert 0 < len(a["tags"]) <= 10 and len(b["tags"]) <= 3
assert all(0 <= t["score"] <= 1 for t in a["tags"])
assert a["request_id"] != b["request_id"] and b["cache_hit"]
assert b["target_nai_model"] == "nai-diffusion-4-5-full"
print(json.dumps({"service":health["service"],"revision":a["revision"],"model":a["model"],"tag_count":len(a["tags"]),
                  "first_ms":a["elapsed_ms"],"cached_ms":b["elapsed_ms"],"cache_hit":b["cache_hit"]}))

if "pipeline" in a:
    import io
    from PIL import Image, ImageOps
    assert a["artist_model"] == "DraconicDragon/Kaloscope-onnx"
    assert len(a["artists"]) == 3 and len({x["tag"] for x in a["artists"]}) == 3
    assert all(x["source"] == "Kaloscope 2.0" for x in a["artists"])
    eligible = a.get("draft_eligible", True)
    if eligible:
        assert all(0.05 <= x["weight"] <= 5 for x in a["artists"])
    else:
        assert all("weight" not in x for x in a["artists"])
        assert a["artist_prompt"] == "" and a["prompt"] == a["pipeline"]["scene"]
    plan = a["pipeline"]
    assert plan["prompt"] == a["prompt"] and a["prompt"].count("::artist:") == (3 if eligible else 0) and plan["scene"]
    if os.environ.get("WUJIE_MODEL", "").endswith("+tipo"):
        assert plan["mode"] == "tipo" and plan["completion_tokens"] > 0
    c = call("/api/predict?refiner=vlm&candidate_count=10", image)
    if "evolution" in health:
        assert len(c["artist_candidates"]) == 10 and len(c["artists"]) == 3
        print("Verified evolution Top 10 + legacy Top 3")
    assert c["pipeline"]["mode"] == "vlm" and c["pipeline"]["completion_tokens"] == 0
    print("Verified flow", plan["mode"], "TIPO tokens", plan["completion_tokens"],
          "accepted", plan["accepted"], "artist scores", [x["score"] for x in a["artists"]])

    def compare(other):
        boundary = "WJ-live-test"
        body = bytearray()
        for key, data in (("reference", image), ("generated", other)):
            body.extend(f'--{boundary}\r\nContent-Disposition: form-data; name="{key}"; filename="image.jpg"\r\nContent-Type: image/jpeg\r\n\r\n'.encode())
            body.extend(data + b"\r\n")
        body.extend(f"--{boundary}--\r\n".encode())
        req = urllib.request.Request(base + "/api/compare", data=bytes(body),
                headers={"Authorization":"Bearer "+token, "Content-Type":"multipart/form-data; boundary="+boundary})
        with urllib.request.urlopen(req, timeout=120) as response:
            return json.load(response)
    same = compare(image)
    assert all(x["reference"] == x["generated"] for x in same["artists"])
    assert not any(same["visual_delta"].values()) and not same["missing"] and not same["added"]
    buf = io.BytesIO()
    with Image.open(io.BytesIO(image)) as src:
        ImageOps.grayscale(src).convert("RGB").save(buf, "JPEG")
    diff = compare(buf.getvalue())
    assert diff["visual_delta"]["饱和度"] < 0 and len(diff["generated_top3"]) == 3
    assert diff["summary"] and any(x["reference"] != x["generated"] for x in diff["artists"])
    print("Verified paired visual feedback", diff["visual_delta"])
elif any(m["name"] == "Camais03/camie-tagger-v2" and m["state"] == "ready" for m in models):
    # Probe ranking independently of the production artist cutoff.
    c = call("/api/predict?artist_threshold=0&artist_top_k=3", image)
    assert c["cache_hit"] and c["artist_model"] == "Camais03/camie-tagger-v2"
    assert len(c["artists"]) == 3
    assert all(x["tag"].startswith("artist:") and x["source"] == c["artist_model"]
               and 0 <= x["score"] <= 1 and x["evidence"] and x["model_fit"] for x in c["artists"])
    assert all(t["category"] in ("general", "character") for t in c["tags"])
    print("Top 3 artist scores at test cutoff 0:", [x["score"] for x in c["artists"]])
