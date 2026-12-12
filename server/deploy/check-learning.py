"""Read-only live checks, authorized in the service's environment. Never echo secrets."""
import json
import os
import sys
import urllib.error
import urllib.request

ROOT = "http://127.0.0.1:8765"
def call(path, data=None, authenticated=True):
    headers={"Content-Type":"application/json"}
    if authenticated:
        headers["Authorization"]="Bearer "+os.environ["WUJIE_TOKEN"]
    request=urllib.request.Request(ROOT+path, None if data is None else json.dumps(data).encode(),headers)
    with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(request,timeout=8) as r:
        assert r.status==200 and r.headers.get("Cache-Control")=="no-store"
        return json.loads(r.read(65536))

h=call("/health?inventory=true")
assert h["service"]=="wujiemeng" and h["api_version"]==1 and h["status"]=="ready"
print("Active models",[(r["name"],r.get("revision")) for r in h["models"] if r["state"]=="ready"])
if "--legacy" in sys.argv:
    sys.exit(0)
cap=h["learning"]
assert cap["contract"]=="learning-v1" and cap["ready"]
target="nai-diffusion-5-full"
stats=call("/api/learning/stats?target_nai_model="+target)
assert stats["store_id"]==cap["store_id"] and stats["memory_version"]>=cap["memory_version"]
data=dict(store_id=cap["store_id"],target_nai_model=target,reference_group="0"*64,group_size=1,
          style_tags=[],artists=[],stage="compose",mode="match",issue="none",limit=1,budget_tokens=200)
assert call("/api/learning/retrieve",data)["items"]==[]
try:
    call("/api/learning/stats?target_nai_model="+target,authenticated=False)
except urllib.error.HTTPError as exc:
    assert exc.code==401
else:
    raise RuntimeError("authentication missing")
print("Learning ready",cap["store_id"],stats["memory_version"])
