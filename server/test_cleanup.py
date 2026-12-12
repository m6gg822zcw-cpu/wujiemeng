import runpy
import sqlite3
import tempfile
import unittest
from contextlib import closing
from pathlib import Path

clean = runpy.run_path(str(Path(__file__).with_name("deploy") / "clean-scores.py"))["clean"]


class CleanupTests(unittest.TestCase):
    def test_only_old_scores(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            db = root / "scores.sqlite3"
            self.assertEqual(clean(root), (0,0))
            self.assertFalse(db.exists())
            protected = root / "models" / "model.onnx"
            protected.parent.mkdir()
            protected.write_bytes(b"keep")
            with closing(sqlite3.connect(db)) as con:
                con.execute("CREATE TABLE scores (key TEXT PRIMARY KEY, value BLOB NOT NULL, used INTEGER NOT NULL)")
                con.executemany("INSERT INTO scores VALUES (?,X'AA',?)", [
                    ("old", 99), ("edge", 100), ("new", 101), ("bad", "invalid")])
                con.commit()
                self.assertEqual(clean(root, 100+48*3600), (1,3))
                self.assertEqual(clean(root, 100+48*3600), (0,3))
                self.assertEqual([x[0] for x in con.execute("SELECT key FROM scores ORDER BY key")],
                                 ["bad","edge","new"])
                self.assertEqual(protected.read_bytes(), b"keep")
                con.execute("CREATE TRIGGER t AFTER DELETE ON scores BEGIN DELETE FROM scores; END")
                with self.assertRaises(RuntimeError):
                    clean(root)
                self.assertEqual(con.execute("SELECT COUNT(*) FROM scores").fetchone()[0],3)

    def test_unexpected_database(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            db = root / "scores.sqlite3"
            with closing(sqlite3.connect(db)) as con:
                con.execute("CREATE TABLE scores (used INTEGER)")
                with self.assertRaises(RuntimeError):
                    clean(root)
            db.rename(root / "unrelated")
            db.symlink_to(root / "unrelated")
            with self.assertRaises(RuntimeError):
                clean(root)
