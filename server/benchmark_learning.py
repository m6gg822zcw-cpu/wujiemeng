"""Run only on synthetic events in a disposable state directory."""
import platform
import resource
import statistics
import tempfile
import time
from pathlib import Path
from learning import Memory
from test_learning import TARGET, event, query

if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        db=Memory(Path(temp))
        baseline=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
        for n in range(1000):
            db.write("feedback",event(db.store,n))
        times=[]
        for i in range(40):
            begin=time.perf_counter()
            r=db.retrieve(query(db.store))
            times.append((time.perf_counter()-begin)*1000)
            assert r["items"][0]["support_groups"]==1000
        assert db.stats(TARGET)["verified_count"]==1
        print(platform.system(), platform.machine(), platform.python_version(),
              "events=1000 queries=40 errors=0 p50_ms=%.2f p95_ms=%.2f maxrss_delta=%d" %
              (statistics.median(times),sorted(times)[37],resource.getrusage(resource.RUSAGE_SELF).ru_maxrss-baseline))
