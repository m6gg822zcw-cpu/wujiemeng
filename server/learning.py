"""Private learning-v1 store. No raw images, prompts or generated model ratings."""
import json
import os
import re
import sqlite3
import statistics
import time
from collections import defaultdict, OrderedDict
from contextlib import contextmanager
from pathlib import Path
from uuid import UUID, uuid4, uuid5

STYLES = set("soft_light hard_light painterly cel_shading fine_line bold_line soft_edge high_contrast low_contrast muted_color vivid_color watercolor semi_realistic flat_color".split())
ISSUES = set("none hard_edges flat_shading heavy_light oversaturated material too_cartoon blur content".split())
VOTES = ("a", "b", "tie", "skip")
EDITABLE = {"revision", "issue", "match_vote", "taste_vote", "single_rating"}


class Problem(Exception):
    def __init__(self, status=422, code="invalid_fields"):
        self.status, self.code = status, code


def check(ok, status=422, code="invalid_fields"):
    if not ok:
        raise Problem(status, code)


def fields(x, names):
    check(type(x) is dict and x.keys() == set(names.split()))


def uid(value):
    check(type(value) is str and len(value) == 36)
    try:
        normal = str(UUID(value))
    except ValueError:
        raise Problem() from None
    check(value.lower() == normal)
    return normal


def model(value):
    check(type(value) is str and re.fullmatch(r"[a-zA-Z0-9_.-]{1,96}", value))
    return value


def digest(value):
    check(type(value) is str and re.fullmatch(r"[a-f0-9]{64}", value))


def artists(items):
    check(type(items) is list and len(items) <= 16)
    seen = set()
    for artist in items:
        fields(artist, "tag weight")
        tag, weight = artist["tag"], artist["weight"]
        check(type(tag) is str and re.fullmatch(r"artist:[\w.()~!+'@& -]{1,113}", tag, re.I))
        tag = "artist:" + "_".join(tag[7:].lower().replace("_", " ").split())
        check(tag not in seen and len(tag) > 7 and re.search(r"\w", tag[7:]))
        seen.add(tag)
        check(type(weight) in (int, float) and 0.05 <= weight <= 5 and round(weight, 2) == weight)
        artist.update(tag=tag, weight=float(weight))


def validate(op, data):
    if op == "revoke":
        fields(data, "store_id event_id revision")
    else:
        common = "store_id target_nai_model reference_group group_size style_tags issue "
        fields(data, common + ("stage mode artists limit budget_tokens" if op == "retrieve" else
                               "event_id task_id revision match_vote taste_vote single_rating is_evaluation a b"))
        model(data["target_nai_model"])
        digest(data["reference_group"])
        check(type(data["group_size"]) is int and 1 <= data["group_size"] <= 4)
        tags = data["style_tags"]
        check(type(tags) is list and len(tags) <= 12 and all(type(t) is str and t in STYLES for t in tags))
        data["style_tags"] = sorted(set(tags))
        check(type(data["issue"]) is str and data["issue"] in ISSUES)
    data["store_id"] = uid(data["store_id"])
    if op == "retrieve":
        check(data["mode"] in ("match", "taste") and data["stage"] in ("compose", "tune"))
        check(type(data["limit"]) is int and 1 <= data["limit"] <= 4)
        check(type(data["budget_tokens"]) is int and data["budget_tokens"] in (200, 600))
        artists(data["artists"])
        return
    data["event_id"] = uid(data["event_id"])
    check(type(data["revision"]) is int and 1 <= data["revision"] <= 2147483647)
    if op == "revoke":
        return
    data["task_id"] = uid(data["task_id"])
    check(data["is_evaluation"] is False)
    for shot in ([data["a"]] if data["b"] is None else [data["a"], data["b"]]):
        fields(shot, "test_id recipe_id reference_group target_nai_model controls_hash artists")
        for k in ("test_id", "recipe_id"):
            shot[k] = uid(shot[k])
        check(all(shot[k] == data[k] for k in ("target_nai_model", "reference_group")))
        if shot["controls_hash"] is not None:
            digest(shot["controls_hash"])
        artists(shot["artists"])
    m, t, s = (data[k] for k in ("match_vote", "taste_vote", "single_rating"))
    check(m in VOTES and t in VOTES)
    if data["b"] is None:
        check(m == t == "skip" and s in ("close", "off"))
    else:
        check(data["a"]["test_id"] != data["b"]["test_id"] and s == "skip" and (m != "skip" or t != "skip"))


def tags(aa):
    return tuple(i["tag"] for i in aa)


def cents(a):
    return int(round(a["weight"] * 100))


def direction(row):
    a, b = row["a"], row["b"]
    if not b or row["group_size"] != 1 or row["issue"] in ("none", "content"):
        return None
    if not a["controls_hash"] or a["controls_hash"] != b["controls_hash"] or tags(a["artists"]) != tags(b["artists"]):
        return None
    diffs = [(i, cents(y)-cents(x)) for i, (x, y) in enumerate(zip(a["artists"], b["artists"])) if cents(y) != cents(x)]
    return diffs[0] if len(diffs) == 1 else None


def eligible(row):
    if row is None:
        return "none"
    return "direction" if direction(row) and any(row[k] in ("a", "b") for k in ("match_vote", "taste_vote")) else "case"


def count_groups(entries):
    # One independent vote per image group. Opposed edits within a group cancel.
    by_group = defaultdict(list)
    for event, delta, vote in entries:
        by_group[event["reference_group"]].append((vote, delta))
    support, oppose = [], 0
    for group in by_group.values():
        votes = {v for v, _ in group}
        if votes == {"b"}:
            support.append(statistics.median([d for _, d in group]))
        elif votes == {"a"}:
            oppose += 1
    return support, oppose


def strong(support, oppose):
    return len(support) >= 3 and len(support) >= 3 * oppose


def encode(x):
    return json.dumps(x, ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False)


class Memory:
    """Calls are serialized by the learning executor; SQLite is the authoritative state."""
    def __init__(self, state):
        self.path = Path(state) / "learning.sqlite3"
        self.path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.proofs = OrderedDict()
        self.safe_path()
        fd = os.open(self.path, os.O_CREAT | os.O_RDWR | getattr(os, "O_NOFOLLOW", 0), 0o600)
        os.close(fd)
        self.path.chmod(0o600)
        with self.transaction(init=True) as db:
            schema = db.execute("PRAGMA user_version").fetchone()[0]
            if schema == 0:
                db.execute("CREATE TABLE meta(store TEXT PRIMARY KEY, version INTEGER NOT NULL)")
                db.execute("INSERT INTO meta VALUES(?,0)", (str(uuid4()),))
                db.execute("CREATE TABLE events(id TEXT PRIMARY KEY, rev INTEGER NOT NULL, model TEXT, group_id TEXT, data TEXT)")
                db.execute("CREATE INDEX by_model ON events(model,group_id)")
                db.execute("CREATE TABLE styles(tag TEXT, id TEXT REFERENCES events(id) ON DELETE CASCADE, PRIMARY KEY(tag,id))")
                db.execute("CREATE INDEX by_event ON styles(id)")
                db.execute("PRAGMA user_version=1")
            elif schema != 1:
                raise sqlite3.DatabaseError("unsupported schema")
            db.execute("SELECT id, data FROM events LIMIT 0")
            db.execute("SELECT tag FROM styles LIMIT 0")
            self.store, _ = self.meta(db)

    def safe_path(self):
        for suffix in ("", "-wal", "-shm", "-journal"):
            file = Path(str(self.path)+suffix)
            if file.is_symlink() or (file.exists() and (not file.is_file() or file.stat().st_nlink != 1)):
                raise OSError("unsafe learning file")

    @contextmanager
    def transaction(self, init=False, write=False):
        self.safe_path()
        db = sqlite3.connect(self.path.resolve().as_uri()+"?mode=rw", uri=True, isolation_level=None, timeout=.35)
        try:
            db.execute("PRAGMA foreign_keys=ON")
            db.execute("PRAGMA secure_delete=ON")
            if init:
                db.execute("PRAGMA journal_mode=WAL")
            db.execute("BEGIN IMMEDIATE" if write or init else "BEGIN")
            yield db
            db.commit()
        finally:
            db.close()

    def meta(self, db):
        row = db.execute("SELECT store,version FROM meta").fetchone()
        if not row or row[0] != getattr(self, "store", row[0]):
            raise sqlite3.DatabaseError("library changed")
        return row

    def health(self):
        with self.transaction() as db:
            key, version = self.meta(db)
            return dict(contract="learning-v1", ready=True, store_id=key, memory_version=version)

    def fusion(self, data):
        """Bounded machine observations, separate from preference learning and TTL caches."""
        check(type(data) is dict and data.get("op") in ("save","read","remove"))
        op=data["op"]
        fields(data, "op store_id model" + {"save":" trial","read":"","remove":" id"}[op])
        with self.transaction() as db:
            store,_=self.meta(db)
        check(uid(data["store_id"]) == store,409,"wrong_store")
        target=model(data["model"])
        def validate_trial(item):
            fields(item,"id artists scores styles change")
            item["id"]=uid(item["id"])
            check(type(item["artists"]) is list and len(item["artists"])>0)
            artists(item["artists"])
            check(type(item["scores"]) is list and len(item["scores"])==12 and
                  all(type(n) is int and 0<=n<=100 for n in item["scores"]))
            check(type(item["styles"]) is list and len(item["styles"])<=14 and
                  all(type(s) is str and s in STYLES for s in item["styles"]))
            check(item["change"] in ("first","better","worse","tie"))
            return item
        if op=="save":
            trial=validate_trial(data["trial"])
        if op=="remove":
            record=uid(data["id"])
        path=self.path.with_name("evolution.sqlite3")
        for suffix in ("","-wal","-journal","-shm"):
            f=Path(str(path)+suffix)
            check(not f.is_symlink() and (not f.exists() or f.is_file() and f.stat().st_nlink==1),503)
        fd=os.open(path,os.O_CREAT|os.O_RDWR|getattr(os,"O_NOFOLLOW",0),0o600)
        os.close(fd)
        db=sqlite3.connect(path,timeout=.35)
        try:
            db.execute("PRAGMA trusted_schema=OFF")
            db.execute("CREATE TABLE IF NOT EXISTS fusion_trials(store TEXT, model TEXT, id TEXT, data TEXT, PRIMARY KEY(store,model,id))")
            with db:
                if op=="save":
                    db.execute("INSERT OR REPLACE INTO fusion_trials VALUES(?,?,?,?)",(store,target,trial["id"],encode(trial)))
                    db.execute("DELETE FROM fusion_trials WHERE rowid IN (SELECT rowid FROM fusion_trials WHERE store=? ORDER BY rowid DESC LIMIT -1 OFFSET 512)",(store,))
                elif op=="remove":
                    db.execute("DELETE FROM fusion_trials WHERE store=? AND model=? AND id=?",(store,target,record))
                results=[]
                if op=="read":
                    for row in db.execute("SELECT data FROM fusion_trials WHERE store=? AND model=? ORDER BY rowid DESC LIMIT 24",(store,target)):
                        item=validate_trial(json.loads(row[0]))
                        if len(encode(results+[item]).encode())>56000:
                            break
                        results.append(item)
                return dict(contract="fusion-v1",trials=results)
        finally:
            db.close()

    def catalog(self, data):
        # Separate, expiring machine assessments. Never mutate human events/version.
        check(type(data) is dict and data.get("op") in ("read","save"))
        write = data["op"] == "save"
        fields(data, "op store_id key model artist" + (" scores post_ids" if write else ""))
        with self.transaction() as db:
            store, _ = self.meta(db)
        check(uid(data["store_id"]) == store, 409, "wrong_store")
        digest(data["key"])
        target = model(data["model"])
        name = data["artist"]
        check(type(name) is str and re.fullmatch(r"artist:[\w.()~!+'@&-]{1,110}",name))
        def checked(scores, ids):
            check(type(scores) is list and len(scores) in (6,12) and
                  all(type(n) is int and 0 <= n <= 100 for n in scores))
            check(type(ids) is list and 1 <= len(ids) <= 5 and
                  all(type(n) is int and 0 < n < 2**53 for n in ids) and len(set(ids)) == len(ids))
            return dict(scores=scores, post_ids=ids)
        if write:
            entry = checked(data["scores"],data["post_ids"])
        path = self.path.with_name("evolution.sqlite3")
        for suffix in ("","-wal","-journal","-shm"):
            f = Path(str(path)+suffix)
            check(not f.is_symlink() and (not f.exists() or f.is_file() and f.stat().st_nlink==1),503)
        fd=os.open(path,os.O_CREAT|os.O_RDWR|getattr(os,"O_NOFOLLOW",0),0o600)
        os.close(fd)
        db=sqlite3.connect(path,timeout=.35)
        now=int(time.time())
        try:
            db.execute("PRAGMA trusted_schema=OFF")
            db.execute("CREATE TABLE IF NOT EXISTS samples(store TEXT,key TEXT,model TEXT,artist TEXT,used INTEGER,data TEXT,PRIMARY KEY(store,key,model,artist))")
            db.execute("CREATE TABLE IF NOT EXISTS profiles(store TEXT,model TEXT,artist TEXT,last_seen INTEGER,PRIMARY KEY(store,model,artist))")
            params=(store,data["key"],target,name)
            with db:
                if write:
                    db.execute("INSERT OR REPLACE INTO samples VALUES(?,?,?,?,?,?)",params+(now,encode(entry)))
                    db.execute("INSERT OR REPLACE INTO profiles VALUES(?,?,?,?)",(store,target,name,now))
                    db.execute("DELETE FROM samples WHERE rowid IN (SELECT rowid FROM samples ORDER BY used DESC,rowid DESC LIMIT -1 OFFSET 2048)")
                row=db.execute("SELECT data FROM samples WHERE store=? AND key=? AND model=? AND artist=? AND used>?",params+(now-172800,)).fetchone()
                if not row:
                    return dict(hit=False)
                item=json.loads(row[0])
                return dict(hit=True,**checked(item["scores"],item["post_ids"]))
        finally:
            db.close()

    def write(self, op, data):
        validate(op, data)
        eid, rev = data["event_id"], data["revision"]
        with self.transaction(write=True) as db:
            key, version = self.meta(db)
            check(key == data["store_id"], 409, "wrong_store")
            old = db.execute("SELECT rev,model,data FROM events WHERE id=?", (eid,)).fetchone()
            row = data if op == "feedback" else None
            payload = encode(row) if row else None
            if old and rev == old[0]:
                check(payload == old[2], 409, "revision_conflict")
            else:
                if row is not None:
                    check(rev == (old[0]+1 if old else 1) and (not old or old[2]), 409, "revision_conflict")
                    if old:
                        before = json.loads(old[2])
                        check(all(v == before[k] for k, v in row.items() if k not in EDITABLE), 409, "identity_conflict")
                else:
                    check(not old or (old[2] and rev > old[0]), 409, "revoked")
                db.execute("DELETE FROM styles WHERE id=?", (eid,))
                db.execute("INSERT OR REPLACE INTO events VALUES(?,?,?,?,?)",
                           (eid, rev, row["target_nai_model"] if row else (old[1] if old else None),
                            row["reference_group"] if row else None, payload))
                if row:
                    db.executemany("INSERT INTO styles VALUES(?,?)", [(t,eid) for t in row["style_tags"]])
                db.execute("UPDATE meta SET version=version+1")
                version += 1
                self.proofs.clear()
            return dict(event_id=eid, revision=rev, state="active" if row else "revoked",
                        eligibility=eligible(row), store_id=key, memory_version=version)

    def stats(self, target):
        model(target)
        with self.transaction() as db:
            key, version = self.meta(db)
            active = revoked = cases = 0
            groups = defaultdict(list)
            for raw, in db.execute("SELECT data FROM events WHERE model=?", (target,)):
                if raw is None:
                    revoked += 1
                    continue
                active += 1
                row = json.loads(raw)
                if eligible(row) == "case":
                    cases += 1
                    continue
                index, delta = direction(row)
                aa = row["a"]["artists"]
                for axis in ("match_vote","taste_vote"):
                    if row[axis] in ("a","b") and len(row["style_tags"]) >= 2:
                        groups[(axis, row["issue"], tags(aa), index, delta > 0, tuple(row["style_tags"]))].append((row, delta, row[axis]))
            verified = 0
            for k, entries in groups.items():
                index = k[3]
                starts = sorted({cents(r["a"]["artists"][index]) for r, _, _ in entries})
                if any(strong(*count_groups([e for e in entries if abs(cents(e[0]["a"]["artists"][index])-start)<=15])) for start in starts):
                    verified += 1
            return dict(store_id=key, memory_version=version, active_events=active, case_count=cases,
                        revoked_events=revoked, verified_count=verified)

    def evidence(self, identifier):
        identifier = uid(identifier)
        with self.transaction() as db:
            _, version = self.meta(db)
            proof = self.proofs.get(identifier)
            check(proof and proof["memory_version"] == version, 404, "expired")
            return proof

    def retrieve(self, data):
        validate("retrieve", data)
        wanted = set(data["style_tags"])
        with self.transaction() as db:
            key, version = self.meta(db)
            check(key == data["store_id"], 409, "wrong_store")
            result = dict(store_id=key, memory_version=version, reason="empty", items=[])
            if not wanted:
                return result
            slots = ",".join("?" for _ in wanted)
            rows = db.execute(f"""SELECT data FROM events WHERE model=? AND group_id<>? AND data IS NOT NULL
                        AND id IN (SELECT id FROM styles WHERE tag IN ({slots})) ORDER BY id""",
                        (data["target_nai_model"],data["reference_group"],*sorted(wanted)))
            return self.rank(data, (json.loads(r[0]) for r in rows), result)

    def rank(self, q, rows, result):
        desired, names = set(q["style_tags"]), tags(q["artists"])
        axis = q["mode"] + "_vote"
        directional = q["stage"] == "tune" and q["group_size"] == 1 and q["issue"] not in ("none","content") and names
        buckets, cases = defaultdict(list), []
        for row in rows:
            aa = row["a"]["artists"]
            overlap = sorted(desired.intersection(row["style_tags"]))
            vote = row[axis]
            if not overlap or (vote == "skip" and (row["b"] or axis == "taste_vote")):
                continue
            score = (len(overlap) / len(desired.union(row["style_tags"])), len(set(names).intersection(tags(aa))))
            if directional and vote in ("a","b") and len(overlap) >= 2 and row["issue"] == q["issue"] and tags(aa) == names:
                diff = direction(row)
                if diff and abs(cents(aa[diff[0]])-cents(q["artists"][diff[0]])) <= 15:
                    buckets[(diff[0],diff[1]>0)].append((row,diff[1],vote))
                    continue
            cases.append((score,row,overlap))
        candidates, verified = [], set()
        for (index, positive), entries in buckets.items():
            support, oppose = count_groups(entries)
            count = len(support)
            valid = strong(support, oppose)
            change = None
            if valid:
                verified.add((index, positive))
                change = max(-15, min(15, round(statistics.median(support)))) / 100
            related = [e[0] for e in entries]
            shared = sorted(desired.intersection(t for r in related for t in r["style_tags"]))
            kind = ("preference" if q["mode"]=="taste" else "support") if valid else ("counter" if oppose > count else "case")
            item = dict(kind=kind, style_tags=shared, issue=q["issue"], artist_tag=names[index],
                        delta=change, support_groups=count, oppose_groups=oppose, strength="verified" if valid else "case")
            candidates.append((item, related))
        conflict = any((index,not sign) in verified for index,sign in verified)
        if conflict:
            for item, _ in candidates:
                item.update(delta=None, strength="case", kind="case")
        candidates.sort(key=lambda pair: (pair[0]["strength"]=="verified",pair[0]["support_groups"],len(pair[0]["style_tags"])), reverse=True)
        for _, row, overlap in sorted(cases, key=lambda e:e[0], reverse=True)[:4]:
            candidates.append((dict(kind="case", style_tags=overlap, issue=row["issue"], artist_tag=None,
                                    delta=None,support_groups=0,oppose_groups=0,strength="case"), [row]))
        cap = {"support":2,"counter":1,"preference":1,"case":2}
        version = result["memory_version"]
        for item, related in candidates:
            if len(result["items"]) >= min(q["limit"], 2 if q["budget_tokens"]==200 else 4):
                break
            if not cap[item["kind"]]:
                continue
            cap[item["kind"]] -= 1
            ids = [r["event_id"] for r in related[:20]]
            proof_id = str(uuid5(UUID(self.store), encode([version,ids,item])))
            self.proofs[proof_id] = dict(id=proof_id,memory_version=version,
                    group_counts=dict(support=item["support_groups"],oppose=item["oppose_groups"]),event_ids=ids,
                    test_ids=list(dict.fromkeys(s["test_id"] for r in related[:20] for s in (r["a"],r["b"]) if s))[:20])
            if len(self.proofs)>512:
                self.proofs.popitem(last=False)
            result["items"].append(dict(item,id=proof_id))
        if result["items"]:
            result["reason"] = "conflict" if conflict else ("hit" if verified else "weak")
        return result
