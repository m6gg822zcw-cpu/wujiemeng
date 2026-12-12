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
