"""Offline, synthetic-only learning contract and isolation checks."""
import concurrent.futures
import copy
import io
import os
import runpy
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch
from uuid import uuid4
from fastapi.testclient import TestClient
from PIL import Image
import app
import tagger
from learning import Memory
from test_service import Fixture

TARGET = "nai-diffusion-5-full"
BASE = "/api/learning/"


def event(key, n):
    common = dict(reference_group=f"{n:064x}", target_nai_model=TARGET)
    def shot(weight):
        return dict(**common, test_id=str(uuid4()),recipe_id=str(uuid4()),controls_hash="b"*64,
                    artists=[dict(tag="artist:example_a",weight=weight),dict(tag="artist:example_b",weight=.85)])
    return dict(**common,store_id=key,event_id=str(uuid4()),task_id=str(uuid4()),revision=1,
                group_size=1,style_tags=["soft_light","painterly"],issue="hard_edges",match_vote="b",
                taste_vote="a",single_rating="skip",is_evaluation=False,a=shot(1.2),b=shot(1.05))


def query(key):
    r = event(key,99999)
    return dict(store_id=key,reference_group=r["reference_group"],target_nai_model=TARGET,group_size=1,
                style_tags=r["style_tags"],issue=r["issue"],mode="match",stage="tune",artists=r["a"]["artists"],
                limit=4,budget_tokens=600)


class LearningTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.path = Path(temp.name)
        self.token = "synthetic-test-"+str(uuid4())
        self.headers={"Authorization":"Bearer "+self.token}
        for ctx in [patch.dict(os.environ,WUJIE_TOKEN=self.token,WUJIE_LEARNING="1"),
                    patch.object(tagger,"STATE",self.path),patch.object(app,"Tagger",Fixture)]:
            ctx.start()
            self.addCleanup(ctx.stop)
        self.start()

    def test_fusion_roundtrip(self):
        path="/api/evolution/fusion"
        def post(op="read",**values):
            return self.client.post(path,headers=self.headers,json={**dict(op=op,store_id=self.key,model=TARGET),**values})
        self.assertEqual(self.client.post(path,json={}).status_code,401)
        trial=dict(id=str(uuid4()),artists=[dict(tag="artist:viov 0",weight=1.25)],scores=[90]*12,
                   styles=["painterly"],change="better")
        self.assertEqual(post("save",trial=trial).status_code,200)
        self.assertEqual(post("save",trial=trial).status_code,200)
        self.assertEqual(len(post().json()["trials"]),1)
        self.assertEqual(post().json()["trials"][0]["artists"][0]["tag"],"artist:viov_0")
        self.assertEqual(post(model="other").json()["trials"],[])
        self.assertEqual(post(store_id=str(uuid4())).status_code,409)
        self.assertEqual(post("save",trial={**trial,"scores":[True]*12}).status_code,422)
        self.assertEqual(post("save",trial={**trial,"prompt":"forbidden"}).status_code,422)
        self.assertEqual(post("remove",id=trial["id"]).status_code,200)
        self.assertEqual(post().json()["trials"],[])
        self.assertEqual(self.get("/health")["learning"]["memory_version"],0)

    def test_evolution_isolated_cache(self):
        from contextlib import closing
        import sqlite3
        p="/api/evolution/catalog"
        request=dict(op="read",store_id=self.key,key="b"*64,model=TARGET,artist="artist:example")
        def post(**values):
            return self.client.post(p,json={**request,**values},headers=self.headers)
        self.assertEqual(self.client.post(p,json=request).status_code,401)
        self.assertFalse(post().json()["hit"])
        self.assertEqual(post(op="save",scores=[99]*6,post_ids=[10,11]).status_code,200)
        self.assertEqual(post().json()["scores"],[99]*6)
        self.assertFalse(post(artist="artist:other").json()["hit"])
        self.assertEqual(post(op="save",scores=[True]*6,post_ids=[1]).status_code,422)
        self.assertEqual(post(op="save",scores=[1]*6,post_ids=[1,1]).status_code,422)
        self.assertEqual(post(url="secret").status_code,422)
        self.assertEqual(post(store_id=str(uuid4())).status_code,409)
        self.assertEqual(self.get("/health")["learning"]["memory_version"],0)
        clean=runpy.run_path(str(Path(__file__).with_name("deploy")/"clean-scores.py"))["clean"]
        clean(self.path,now=time.time()+48*3600+2)
        self.assertFalse(post().json()["hit"])
        with closing(sqlite3.connect(self.path/"evolution.sqlite3")) as db:
            self.assertEqual(db.execute("SELECT count(*) FROM profiles").fetchone()[0],1)

    def start(self):
        self.client = TestClient(app.app)
        self.client.__enter__()
        self.addCleanup(self.client.__exit__,None,None,None)
        self.key = self.get("/health")["learning"]["store_id"]

    def get(self,path,code=200):
        r=self.client.get(path, headers=self.headers)
        self.assertEqual(r.status_code,code)
        return r.json()

    def post(self,op,row,code=200):
        r=self.client.post(BASE+op,headers=self.headers,json=row)
        self.assertEqual(r.status_code,code,r.text)
        self.assertEqual(r.headers["cache-control"],"no-store")
        return r.json()

    def lookup(self,**changes):
        return self.post("retrieve",dict(query(self.key),**changes))

    def revoke(self,e):
        return self.post("revoke",dict(store_id=self.key,event_id=e["event_id"],revision=e["revision"]+1))

    def test_vote_thresholds_edit_revoke_evidence(self):
        self.assertEqual(self.lookup()["items"],[])
        a=[event(self.key,i) for i in range(5)]
        for i,e in enumerate(a[:3]):
            self.post("feedback",e)
            self.assertEqual(self.post("feedback",e)["memory_version"],i+1)
            self.assertEqual(self.lookup()["items"][0]["delta"],-.15 if i==2 else None)
        self.assertIsNone(self.lookup(mode="taste")["items"][0]["delta"])
        self.assertIsNone(self.lookup(reference_group=a[1]["reference_group"])["items"][0]["delta"])
        self.assertEqual(self.lookup(target_nai_model="nai-diffusion-4-5-full")["items"],[])
        self.assertEqual(self.lookup(style_tags=[])["items"],[])
        for tweak in (dict(stage="compose"),dict(issue="content"),dict(artists=[]),dict(group_size=2),
                      dict(style_tags=["soft_light"]),dict(artists=a[0]["a"]["artists"][::-1])):
            self.assertIsNone(self.lookup(**tweak)["items"][0]["delta"])
        for i in range(3,5):
            a[i]["match_vote"]="a"
            self.post("feedback",a[i])
            item=self.lookup()["items"][0]
            self.assertEqual(item["delta"],-.15 if i==3 else None)
            self.assertEqual(item["oppose_groups"],i-2)
        a[4].update(revision=2,match_vote="b")
        self.post("feedback",a[4])
        item=self.lookup()["items"][0]
        self.assertEqual(item["support_groups"],4)
        url=BASE+"evidence/"+item["id"]
        self.assertEqual(len(self.get(url)["test_ids"]),10)
        self.revoke(a[4])
        self.get(url,404)
        self.revoke(a[1])
        self.assertIsNone(self.lookup()["items"][0]["delta"])
        self.post("feedback",a[1],409)
        self.assertEqual(self.get(BASE+"stats?target_nai_model="+TARGET)["revoked_events"],2)

    def test_group_dedup_and_opposite_directions(self):
        for i in (1,2,2,2):
            self.post("feedback",event(self.key,i))
        self.assertEqual(self.lookup()["items"][0]["support_groups"],2)
        self.post("feedback",dict(event(self.key,2),match_vote="a"))
        self.assertEqual(self.lookup()["items"][0]["support_groups"],1)
        for i in (3,4,5,6,7):
            e=event(self.key,i)
            if i>4:
                e["b"]["artists"][0]["weight"]=1.5
            self.post("feedback",e)
        result=self.lookup()
        self.assertEqual(result["reason"],"conflict")
        self.assertTrue(all(x["delta"] is None for x in result["items"]))

    def test_cases_and_invalid_inputs(self):
        for i in range(6):
            e=event(self.key,i)
            if i==0: e["a"]["controls_hash"]=None
            if i==1: e["a"]["controls_hash"]="f"*64
            if i==2: e["issue"]="content"
            if i==3: e["a"]["artists"][1]["weight"]=.9
            if i==4: e["group_size"]=2
            if i==5: e.update(b=None,match_vote="skip",taste_vote="skip",single_rating="close")
            self.assertEqual(self.post("feedback",e)["eligibility"],"case")
        self.assertIsNone(self.lookup()["items"][0]["delta"])
        e=event(self.key,9)
        for change in (dict(group_size=True),dict(is_evaluation=True),dict(match_vote="skip",taste_vote="skip"),
                       dict(style_tags=["hair"]),dict(extra="forbidden"),dict(unknown=1)):
            self.post("feedback",dict(e,**change),422)
        self.post("feedback",dict(e,store_id=str(uuid4())),409)
        for weight in (0, True, 5.12, 0.354, "1"):
            e["b"]["artists"][1]["weight"]=weight
            self.post("feedback",e,422)

    def test_guards(self):
        for op in ("feedback","revoke","retrieve"):
            self.assertEqual(self.client.post(BASE+op).status_code,401)
        for op in ("stats","evidence/"+str(uuid4())):
            self.assertEqual(self.client.get(BASE+op).status_code,401)
        for payload,fmt,code in [(b"{secret","application/json",422),(b"{}", "text/plain",415),
                                (iter([b"x"*65536,b"x"]),"application/json",413)]:
            r=self.client.post(BASE+"feedback",headers=dict(self.headers,**{"Content-Type":fmt}),content=payload)
            self.assertEqual(r.status_code,code)
            self.assertNotIn("secret",r.text)
        self.assertEqual(self.get("/health?inventory=true")["api_version"],1)
        self.get(BASE+"stats",422)

    def test_offline_replay_and_isolation(self):
        e=event(self.key,1)
        self.assertEqual(self.revoke(e),self.revoke(e))
        self.post("feedback",e,409)
        e=event(self.key,2)
        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            responses=list(pool.map(lambda _: self.post("feedback",e),range(4)))
        self.assertTrue(all(r["memory_version"]==2 for r in responses))
        self.post("feedback",dict(e,match_vote="a"),409)
        self.post("feedback",dict(e,revision=2,task_id=str(uuid4())),409)
        clean=runpy.run_path(str(Path(__file__).parent/"deploy/clean-scores.py"))
        clean["clean"](self.path)
        db=Memory(self.path)
        self.assertEqual(db.store,self.key)
        self.assertEqual(db.stats(TARGET)["active_events"],1)
        self.assertEqual(db.health()["memory_version"],2)
        self.assertEqual(db.path.stat().st_mode & 0o077,0)

    def test_inference_independent(self):
        data=io.BytesIO()
        Image.new("RGB",(8,8),"blue").save(data,format="PNG")
        with concurrent.futures.ThreadPoolExecutor(2) as pool:
            task=pool.submit(self.lookup)
            for _ in range(50):
                if self.get("/health")["status"]=="ready":break
                time.sleep(.01)
            r=self.client.post("/api/predict",headers={**self.headers,"Content-Type":"image/png"},content=data.getvalue())
            self.assertEqual(r.status_code,200)
            self.assertEqual(task.result()["reason"],"empty")

    def test_unavailable_keeps_health(self):
        with tempfile.TemporaryDirectory() as tmp:
            path=Path(tmp)/"learning.sqlite3"
            path.write_bytes(b"corrupt database")
            with patch.object(tagger,"STATE",Path(tmp)),TestClient(app.app) as other:
                self.assertFalse(other.get("/health",headers=self.headers).json()["learning"]["ready"])
                self.assertEqual(other.post(BASE+"retrieve",headers=self.headers,json=query(self.key)).status_code,503)
            path.unlink()
            path.symlink_to(self.path/"learning.sqlite3")
            with self.assertRaises(OSError):Memory(Path(tmp))
