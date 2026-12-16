"""Contract tests using the HTTP and image paths without downloading weights."""
import io
import os
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch, Mock

import numpy as np
from fastapi.testclient import TestClient
from PIL import Image
import app
import tagger
from tagger import prepare_image


class Fixture:
    def __init__(self):
        self.labels = [("watercolor_(medium)", 0), ("guy", 4), ("safe", 9)]
        self.cache = set()
        self.size = 448
        self.model_bytes = 1024
        self.session = Mock()
        self.session.get_providers.return_value = ["CPUExecutionProvider"]

    def scores(self, raw):
        prepare_image(raw, 8)
        hit = raw in self.cache
        self.cache.add(raw)
        return np.array([.905, .3, .99]), hit


class CompositionTests(unittest.TestCase):
    @staticmethod
    def fixture():
        m = Fixture()
        m.spec = tagger.MODELS["camie-v2"]
        m.labels = [("1girl", 0), ("blue_dress", 0), ("sora", 4), ("looking_at_viewer", 0),
                    ("window", 0), ("backlighting", 0), ("false_artist", 1), ("general", 9)]
        m.scores = Mock(return_value=(np.array([.98,.61,.71,.72,.68,.18,.99,.99]), False))
        m.aux = Fixture()
        m.aux.spec = tagger.KALOSCOPE
        m.aux.labels = [("one",1), ("two",1), ("three",1), ("four",1)]
        m.aux.scores = Mock(return_value=(np.array([.21,.32,.03,.44]), True))
        m.tipo = Mock()
        m.tipo.expand.return_value = ("window, backlighting, red dress, artist:untrusted, 2girls, red hair", 21)
        return m

    def test_fusion_optional_regions_and_aliases(self):
        m=self.fixture()
        m.aux.kalo=True
        token="fusion-test-01234567890123456789"
        image=io.BytesIO()
        Image.effect_noise((420,540),100).convert("RGB").save(image,"PNG")
        raw=image.getvalue()
        h={"Authorization":"Bearer "+token,"Content-Type":"image/png"}
        with patch.dict(os.environ,WUJIE_TOKEN=token),patch.object(app,"Tagger",lambda:m),TestClient(app.app) as client:
            for i in range(100):
                health=client.get("/health",headers=h).json()
                if health["status"]=="ready": break
                time.sleep(.01)
            self.assertEqual(health["fusion"]["contract"],"fusion-v1")
            self.assertNotIn("fusion",client.post("/api/predict",content=raw,headers=h).json())
            self.assertEqual(client.post("/api/predict?fusion_depth=4",content=raw,headers=h).status_code,422)
            r=client.post("/api/predict?fusion_depth=2",content=raw,headers=h).json()
            self.assertEqual(r["profile_revision"], health["profile_revision"])
            self.assertEqual(len(r["artists"]),3)
            self.assertEqual(len(r["fusion"]["regions"]),2)
            self.assertEqual(len(r["fusion"]["axes"]),12)
            self.assertTrue(r["fusion"]["regions"][0]["artists"])
            self.assertTrue(all(v==0 for row in app.composer.regional_delta(raw,raw).values() for v in row.values()))

    def test_ranked_candidates_preserve_legacy_trio(self):
        m=self.fixture()
        m.aux.labels=[("artist_"+str(i),1) for i in range(13)]
        m.aux.scores=Mock(return_value=(np.arange(13)/100,True))
        for count in (3,6,10):
            data=tagger.predict(m,b"sample",4,.35,"nai",[],refiner="vlm",candidate_count=count)
            self.assertEqual(len(data["artists"]),3)
            self.assertEqual(len(data["artist_candidates"]),count)
            self.assertEqual(data["artist_candidates"][0]["tag"],"artist:artist 12")
            self.assertEqual(data["prompt"].count("::artist:"),3)
            self.assertTrue(all("weight" not in row for row in data["artist_candidates"]))

    def test_flat_artist_scores_stay_unweighted_in_both_orders(self):
        m = self.fixture()
        m.aux.labels = [(f"artist_{i}", 1) for i in range(10000)]
        m.aux.scores = Mock(return_value=(np.full(10000, .0001), True))
        for _ in range(2):
            data = tagger.predict(m, b"sample", 10, .35, "nai", [], candidate_count=10)
            self.assertFalse(data["draft_eligible"])
            self.assertEqual(len(data["artist_candidates"]), 10)
            self.assertEqual(len(data["artists"]), 3)
            self.assertTrue(all("weight" not in row for row in data["artists"]))
            self.assertEqual(data["artist_prompt"], "")
            self.assertEqual(data["pipeline"]["prompt"], data["pipeline"]["scene"])
            self.assertNotIn("artist:", m.tipo.expand.call_args.args[0])
            m.aux.labels.reverse()

    def test_candidate_margin_includes_fourth_and_honors_threshold(self):
        m = self.fixture()
        for scores, threshold, allowed in [
            ([.36, .24, .2, .2], .1, False), ([.4, .25, .16, .159], .1, False),
            ([.4, .25, .16, .1], .17, False), ([.4, .25, .16, .1], .1, True)
        ]:
            m.aux.scores = Mock(return_value=(np.array(scores), True))
            data = tagger.predict(m, b"sample", 10, .35, "nai", [], artist_threshold=threshold)
            self.assertEqual(data["draft_eligible"], allowed)
            self.assertEqual(len(data["artist_candidates"]), 3)
            self.assertEqual(data["prompt"].count("::artist:"), 3 if allowed else 0)

    def test_paired_delta_points_preserve_raw_fractions(self):
        m = self.fixture()
        def image(level):
            buf = io.BytesIO()
            Image.new("RGB", (360, 360), (level,)*3).save(buf, "PNG")
            return buf.getvalue()
        for left, right, expected in [(75,105,11.76),(75,75,0),(105,75,-11.76)]:
            a, b = image(left), image(right)
            report = app.composer.compare(m, a, b)
            self.assertEqual(report["visual_delta"]["亮度"], expected)
            raw = app.composer.regional_delta(a, b)
            points = app.composer.regional_points(raw)
            self.assertEqual(set(points), {"上部", "中央", "下部"})
            for area in points:
                self.assertAlmostEqual(raw[area]["亮度"], (right-left)/255, places=4)
                self.assertEqual(points[area]["亮度"], expected)

    def test_kaloscope_class_ids(self):
        with tempfile.TemporaryDirectory() as tmp:
            table = Path(tmp) / "class_mapping.csv"
            table.write_text("class_id,class_name\n2,third\n0,first\n1,unknown\n")
            self.assertEqual(tagger.kaloscope_labels(table), [("first", 1), ("unknown", -1), ("third", 1)])
            for bad in ("0,a\n0,b", "0,a\n2,b"):
                table.write_text("class_id,class_name\n" + bad)
                with self.assertRaises(ValueError):
                    tagger.kaloscope_labels(table)

    def test_parallel_even_with_slow_branch(self):
        import threading
        barrier = threading.Barrier(2, timeout=3)
        m = self.fixture()
        def sync(raw):
            barrier.wait()
            return np.zeros(3), True
        m.scores = m.aux.scores = sync
        _, _, hit = tagger.composer.parallel(m, b"both")
        self.assertTrue(hit)

    def test_factual_prompt_and_vlm_branch(self):
        m = self.fixture()
        data = tagger.predict(m, b"image", 3, .35, "nai", [])
        self.assertEqual([t["tag"] for t in data["tags"]], ["1girl", "sora", "blue dress"])
        self.assertEqual([a["tag"] for a in data["artists"]], ["artist:four","artist:two","artist:one"])
        prefix = m.tipo.expand.call_args.args[0]
        self.assertIn("artist: four, two, one", prefix)
        self.assertIn("characters: sora", prefix)
        self.assertIn("blue dress", prefix)
        self.assertIn("backlighting", data["prompt"])
        self.assertLess(data["prompt"].index("window"), data["prompt"].index("looking at viewer"))
        self.assertEqual(data["prompt"].count("::artist:"), 3)
        for invalid in ("false artist","untrusted","red dress","2girls","red hair"):
            self.assertNotIn(invalid, data["prompt"])
        draft = tagger.predict(m, b"image", 3, .35, "nai", [], refiner="vlm")
        self.assertEqual(draft["pipeline"]["mode"], "vlm")
        self.assertEqual(m.tipo.expand.call_count, 1)
        self.assertNotIn("backlighting", draft["prompt"])

    def test_visual_feedback_and_access(self):
        token = "mock-auth-test-private-0000"
        h = {"Authorization": "Bearer " + token}
        def pic(color):
            stream = io.BytesIO()
            Image.new("RGB",(25, 12),color).save(stream, format="PNG")
            return stream.getvalue()
        img = pic("red")
        self.assertEqual(prepare_image(img, 448, kalo=True).shape, (1,3,448,448))
        self.assertEqual(tagger.profile(tagger.DUAL + "+tipo")[-1], tagger.KALOSCOPE)
        with patch.dict(os.environ, WUJIE_TOKEN=token), patch.object(app, "PAIRED", True), \
                patch.object(app, "Tagger", self.fixture), TestClient(app.app) as client:
            for _ in range(80):
                if client.get("/health",headers=h).json()["status"] == "ready":
                    break
                time.sleep(.02)
            files = {"reference": ("ref.png", img), "generated": ("test.png", pic("gray"))}
            self.assertEqual(client.post("/api/compare", files=files).status_code,401)
            self.assertEqual(client.post("/api/compare",headers=h,files={"generated":files["generated"]}).status_code,422)
            reply = client.post("/api/compare", headers=h, files=files)
            self.assertEqual(reply.status_code, 200, reply.text)
            report = reply.json()
            self.assertLess(report["visual_delta"]["饱和度"], 0)
            self.assertNotIn("regional_delta_points", report)
            regional = client.post("/api/compare?fusion_depth=1", headers=h, files=files).json()
            self.assertEqual(regional["regional_delta_points"], app.composer.regional_points(regional["regional_delta"]))
            self.assertEqual(len(report["artists"]),3)
            self.assertIn("artist:four", report["summary"])
            self.assertEqual(reply.headers["cache-control"],"no-store")
            with patch.object(app, "PAIRED", False):
                self.assertEqual(client.post("/api/compare",headers=h,files=files).status_code,409)
            app.app.state.active = 2
            self.assertEqual(client.post("/api/compare",headers=h,files=files).status_code,429)
            app.app.state.active = 0


class ArtistTests(unittest.TestCase):
    def test_fixed_profiles(self):
        self.assertEqual(tagger.profile("wd14-v2+camie-v2")[0].repo, "SmilingWolf/wd-v1-4-swinv2-tagger-v2")
        for invalid in ["", "../../", "wd14-v2+wd-v3", "camie-v2+camie-v2", "wd-v3+camie-v2+camie-v2"]:
            with self.assertRaises(ValueError):
                tagger.profile(invalid)
        for key, spec in tagger.MODELS.items():
            self.assertEqual(len(spec.rev), 40)
            if key != "wd-v3":
                self.assertEqual(len(bytes.fromhex(spec.sha256)), 32)

    def test_metadata_and_processing(self):
        import json
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "camie.json"
            mapping = {"idx_to_tag": {"1": "b", "0": "a", "2": "c"},
                       "tag_to_category": {"b": "artist", "a": "general", "c": "copyright"}}
            path.write_text(json.dumps({"model_info": {"img_size": 8}, "dataset_info": {
                "total_tags": 3, "tag_mapping": mapping}}))
            self.assertEqual(tagger.camie_labels(path), ([("a", 0), ("b", 1), ("c", -1)], 8))
            mapping["tag_to_category"]["b"] = "character"
            path.write_text(json.dumps({"model_info": {"img_size": 8}, "dataset_info": {
                "total_tags": 3, "tag_mapping": mapping}}))
            with self.assertRaises(ValueError):
                tagger.camie_labels(path)
        data = io.BytesIO()
        Image.new("RGB", (4, 2), "red").save(data, format="PNG")
        x = prepare_image(data.getvalue(), 8, True)
        self.assertEqual(x.shape, (1, 3, 8, 8))
        self.assertEqual(x.dtype, np.float32)
        self.assertAlmostEqual(float(x[0,0,3,4]), .515/.229, places=5)
        self.assertLess(abs(x[0,2,0,1]), .02)

    def test_separate_artist_ranking_and_fallback(self):
        m = Fixture()
        m.scores = Mock(return_value=(np.array([.9, .8, .99]), True))
        aux = Fixture()
        aux.spec = tagger.MODELS["camie-v2"]
        aux.labels = [("alpha_one", 1), ("1girl", 0), ("beta", 1), ("x", 4)]
        aux.artist_indices = np.array([0, 2])
        aux.scores = Mock(return_value=(np.array([.22, .99, .57, .98]), False))
        m.aux = aux
        library = [dict(tag="artist:local", group="水彩", note="", id="1")]
        data = tagger.predict(m, b"test", 3, .85, "target", library)
        self.assertEqual([a["tag"] for a in data["artists"]], ["artist:beta", "artist:alpha one"])
        self.assertEqual(data["artists"][0]["source"], aux.spec.repo)
        self.assertFalse(data["cache_hit"])
        self.assertEqual([x["tag"] for x in data["tags"]], ["watercolor (medium)"])
        result = tagger.predict(m, b"test", 3, .85, "target", library, .6)
        self.assertEqual(result["artists"][0]["tag"], "artist:local")
        self.assertNotIn("score", result["artists"][0])
        self.assertEqual(tagger.predict(m, b"test", 3, .85, "target", [], .6)["artists"], [])
        self.assertEqual(len(tagger.predict(m, b"test", 3, .85, "target", [], .1, 1)["artists"]), 1)

    def test_combined_inventory(self):
        pair = tagger.profile("wd14-v2+camie-v2")
        with tempfile.TemporaryDirectory() as tmp, patch.object(tagger, "STATE", Path(tmp)):
            for spec in pair:
                base = Path(tmp) / "models" / ("models--" + spec.repo.replace("/", "--")) / "snapshots" / spec.rev
                base.mkdir(parents=True)
                (base / spec.weights).write_bytes(b"weights")
                (base / spec.metadata).write_bytes(b"meta")
            m = Fixture()
            m.aux = Fixture()
            m.aux.artist_indices = np.array([1])
            with patch.object(tagger, "ACTIVE", pair):
                rows, _ = tagger.inventory(m, "ready")
                self.assertEqual([r["name"] for r in rows], [s.repo for s in pair])
                self.assertEqual(rows[1]["artist_label_count"], 1)
            with patch.object(tagger, "ACTIVE", pair[:1]):
                rows, _ = tagger.inventory(m, "ready")
                self.assertEqual(rows[1]["state"], "downloaded")


class ServiceTests(unittest.TestCase):
    def test_inventory(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(tagger, "STATE", Path(tmp)):
            cache = Path(tmp) / "models"
            current = cache / ("models--" + tagger.REPO.replace("/", "--")) / "snapshots" / tagger.REV
            current.mkdir(parents=True)
            (current / "model.onnx").write_bytes(b"current")
            extra = Path(tmp) / "additional"
            extra.mkdir()
            (extra / "ink.onnx").write_bytes(b"ink")
            (extra / "labels.csv").write_text("label")
            (cache / "test.ONNX").write_bytes(b"test")
            (cache / "outside.onnx").symlink_to(extra / "ink.onnx")
            (cache / "blank.onnx").touch()
            (cache / "temp.onnx.incomplete").write_bytes(b"unfinished")
            with patch.dict(os.environ, WUJIE_ONNX_DIR=str(extra)):
                rows, notices = tagger.inventory(None, "loading")
                self.assertFalse(notices)
                self.assertEqual([r["state"] for r in rows], ["loading", "incomplete", "downloaded"])
                self.assertEqual(rows[0]["bytes"], 7)
                self.assertEqual(rows[2]["name"], "ink.onnx")
                self.assertNotIn(tmp, str(rows))

    def test_contract(self):
        token = "local-contract-token-000001"
        with patch.dict(os.environ, WUJIE_TOKEN=token), patch.object(app, "Tagger", Fixture), TestClient(app.app) as client:
            h = {"Authorization": "Bearer " + token}
            self.assertEqual(client.get("/health").status_code, 401)
            for _ in range(60):
                if client.get("/health", headers=h).json()["status"] == "ready":
                    break
                time.sleep(.02)
            self.assertEqual(client.get("/health?inventory=true").status_code, 401)
            self.assertNotIn("models", client.get("/health", headers=h).json())
            first = client.get("/health?inventory=true", headers=h).json()["models"][0]
            self.assertEqual(first["state"], "ready")
            self.assertEqual(first["label_count"], 3)
            b = io.BytesIO()
            Image.new("RGBA", (9, 3), (255,0,0,255)).save(b, format="PNG")
            image = b.getvalue()
            tensor = prepare_image(image, 9)
            self.assertEqual(tensor[0,4,4].tolist(), [0,0,255])
            self.assertEqual(tensor[0,0,0].tolist(), [255,255,255])
            r = client.post("/api/predict?target_nai_model=nai-test", headers=h, files={"file":("a.png",image,"image/png")})
            self.assertEqual(r.status_code,200,r.text)
            data = r.json()
            self.assertEqual(data["target_nai_model"],"nai-test")
            self.assertEqual([t["tag"] for t in data["tags"]], ["watercolor (medium)"])
            self.assertTrue(all(a["source"] and a["model_fit"] for a in data["artists"]))
            raw_headers = dict(h, **{"Content-Type":"image/png"})
            r = client.post("/api/predict?threshold=1&top_k=3", headers=raw_headers, content=image)
            self.assertTrue(r.json()["cache_hit"])
            self.assertEqual(r.json()["tags"],[])
            self.assertEqual(client.post("/api/predict",headers=raw_headers,content=b"broken").status_code,422)
            self.assertEqual(client.post("/api/predict?top_k=999",headers=raw_headers, content=image).status_code,422)
            app.app.state.active = 2
            self.assertEqual(client.post("/api/predict",headers=raw_headers,content=image).status_code,429)
            app.app.state.active = 0
            self.assertEqual(client.post("/api/predict",headers=raw_headers,content=b"x"*(app.MAX_BYTES+65537)).status_code,413)


if __name__ == "__main__":
    unittest.main()
