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
