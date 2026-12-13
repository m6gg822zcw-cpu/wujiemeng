"""Bounded, authenticated transport independent of the model worker."""
import asyncio
import json
import os
from concurrent.futures import ThreadPoolExecutor
from functools import partial

from fastapi import Request, HTTPException
from fastapi.responses import JSONResponse
from learning import Memory, Problem, check

LIMIT = 65536


def unique(pairs):
    d = dict(pairs)
    check(len(d) == len(pairs))
    return d


class Service:
    def __init__(self):
        self.pool = ThreadPoolExecutor(1, thread_name_prefix="learning")
        self.db = None
        self.pending = 0

    async def start(self, state):
        if os.environ.get("WUJIE_LEARNING", "1") != "0":
            try:
                self.db = await asyncio.get_running_loop().run_in_executor(self.pool, Memory, state)
            except Exception as exc:
                print("Learning disabled:", type(exc).__name__, flush=True)

    async def run(self, method, *args):
        check(self.db is not None, 503, "unavailable")
        check(self.pending < 8, 429, "busy")
        self.pending += 1
        try:
            fn = partial(getattr(self.db, method), *args)
            return await asyncio.get_running_loop().run_in_executor(self.pool, fn)
        except Problem:
            raise
        except Exception:
            raise Problem(503, "unavailable") from None
        finally:
            self.pending -= 1

    async def health(self):
        try:
            return await asyncio.wait_for(self.run("health"), .25)
        except (Problem, asyncio.TimeoutError):
            return dict(contract="learning-v1", ready=False)


def reply(data, status=200):
    resp = JSONResponse(data, status_code=status, headers={"Cache-Control":"no-store"})
    check(len(resp.body) <= LIMIT, 503, "response_limit")
    return resp


def register(app, authorize):
    @app.exception_handler(Problem)
    async def rejected(request, exc):
        return reply(dict(code=exc.code, detail="学习请求未完成"), exc.status)

    def auth(req):
        try:
            authorize(req)
        except HTTPException:
            raise Problem(401,"unauthorized") from None

    @app.get("/api/learning/stats")
    async def stats(request: Request):
        auth(request)
        check(list(request.query_params.multi_items()) == [("target_nai_model",request.query_params.get("target_nai_model"))])
        return reply(await app.state.learning.run("stats",request.query_params["target_nai_model"]))

    @app.get("/api/learning/evidence/{identifier}")
    async def proof(identifier: str, request: Request):
        auth(request)
        check(not request.query_params)
        return reply(await app.state.learning.run("evidence",identifier))

    @app.post("/api/evolution/fusion")
    async def fusion(request: Request):
        return await process("fusion", request)

    @app.post("/api/evolution/catalog")
    async def catalog(request: Request):
        return await process("catalog", request)

    @app.post("/api/learning/{op}")
    async def post(op: str, request: Request):
        auth(request)
        check(op in ("feedback","revoke","retrieve"),404,"not_found")
        return await process(op, request)

    async def process(op, request):
        auth(request)
        check(not request.query_params)
        check(request.headers.get("content-type","").split(";")[0].strip().lower()=="application/json",415,"json_required")
        buf = bytearray()
        async for chunk in request.stream():
            check(len(buf)+len(chunk) <= LIMIT,413,"too_large")
            buf.extend(chunk)
        try:
            data = json.loads(buf.decode("utf-8"),object_pairs_hook=unique)
        except (ValueError,RecursionError):
            raise Problem(422,"invalid_json") from None
        if op == "fusion":
            return reply(await app.state.learning.run("fusion",data))
        if op == "catalog":
            return reply(await app.state.learning.run("catalog",data))
        if op == "retrieve":
            return reply(await app.state.learning.run("retrieve",data))
        return reply(await app.state.learning.run("write",op,data))
