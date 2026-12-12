"""Run on a disposable deployment with real weights and the supplied illustration."""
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
assert len(models) == 1 and active["provider"] == "CPUExecutionProvider"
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
