"""Expire stale inference scores without traversing model or user directories."""
from contextlib import closing
from pathlib import Path
import sqlite3
import time

STATE = Path("/var/lib/wujiemeng-inference")
RETENTION = 48 * 3600


def clean(state=STATE, now=None):
    db = state / "scores.sqlite3"
    if db.is_symlink() or state.is_symlink():
        raise RuntimeError("拒绝通过符号链接访问分数缓存")
    observations=state / "evolution.sqlite3"
    if observations.exists():
        for suffix in ("","-wal","-shm","-journal"):
            f=Path(str(observations)+suffix)
            if f.is_symlink() or f.exists() and (not f.is_file() or f.stat().st_nlink!=1):
                raise RuntimeError("画师缓存路径异常")
        with closing(sqlite3.connect(observations.as_uri()+"?mode=rw",uri=True,timeout=5)) as aux:
            aux.execute("PRAGMA trusted_schema=OFF")
            with aux:
                if aux.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='samples'").fetchone():
                    if aux.execute("SELECT 1 FROM sqlite_master WHERE type='trigger' AND tbl_name='samples'").fetchone():
                        raise RuntimeError("画师缓存存在未知触发器")
                    aux.execute("DELETE FROM samples WHERE typeof(used)='integer' AND used<=?",(int(time.time() if now is None else now)-RETENTION,))
    if not db.exists():
        return 0, 0
    cutoff = int(time.time() if now is None else now) - RETENTION
    # mode=rw prevents opening a new database if the file is removed during startup.
    with closing(sqlite3.connect(db.as_uri() + "?mode=rw", uri=True, timeout=5)) as con:
        con.execute("PRAGMA trusted_schema=OFF")
        with con:
            con.execute("BEGIN IMMEDIATE")
            schema = [(r[1], r[2].upper()) for r in con.execute("PRAGMA table_info(scores)")]
            if schema != [("key", "TEXT"), ("value", "BLOB"), ("used", "INTEGER")]:
                raise RuntimeError("分数缓存结构不匹配，停止清理")
            if con.execute("SELECT 1 FROM sqlite_master WHERE type='trigger' AND tbl_name='scores'").fetchone():
                raise RuntimeError("分数缓存包含未知触发器，停止清理")
            removed = con.execute("DELETE FROM scores WHERE typeof(used)='integer' AND used < ?", (cutoff,)).rowcount
            remaining = con.execute("SELECT count(*) FROM scores").fetchone()[0]
    return removed, remaining


if __name__ == "__main__":
    removed, remaining = clean()
    print(f"缓存清理完成 · 48 小时未使用 · 删除 {removed} 条 · 保留 {remaining} 条")
