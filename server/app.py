import asyncio
from typing import Literal
import composer
import learning_api
import tagger
from tagger import PAIRED
import hmac
import json
import os
import time
import traceback
from concurrent.futures import ThreadPoolExecutor
from contextlib import asynccontextmanager
from pathlib import Path
from uuid import uuid4

from fastapi import FastAPI, HTTPException, Query, Request
from fastapi.responses import FileResponse, JSONResponse
from starlette.datastructures import UploadFile
from tagger import MAX_BYTES, MIRROR, REPO, REV, Tagger, predict, inventory as list_models

HERE = Path(__file__).resolve().parent
# Includes both ONNX heads and the optional prompt refiner. Older clients
# continue to read model / revision as the primary ONNX identity.
PROFILE_REVISION = "|".join(s.repo + "@" + s.rev for s in tagger.ACTIVE +
                            ((tagger.TIPO,) if tagger.WITH_TIPO else ()))


@asynccontextmanager
async def lifespan(app):
    token = os.environ.get("WUJIE_TOKEN", "").strip()
    if len(token) < 24 or not token.isascii():
        raise RuntimeError("WUJIE_TOKEN 需要至少 24 个 ASCII 字符")
    app.state.token = token.encode()
    app.state.model = None
    app.state.error = ""
    app.state.active = 0
    pool = ThreadPoolExecutor(max_workers=1)
    app.state.pool = pool
    library = HERE.parent / "Extensions" / "huapi-distiller" / "library.json"
    app.state.artists = json.loads(library.read_text())["artists"] if library.is_file() else []

    app.state.aliases = {}
    file = tagger.STATE / "fusion-aliases.json"
    if file.is_file() and not file.is_symlink() and file.stat().st_size <= 512000:
        try:
            mapping = json.loads(file.read_text(encoding="utf8"))
            if type(mapping) is dict and len(mapping)<=4096:
                pairs = {composer.artist_key(k):composer.artist_key(v) for k,v in mapping.items()}
                app.state.aliases = {k:v for k,v in pairs.items() if k and v and v not in pairs}
        except (ValueError,OSError,AttributeError):
            print("Invalid optional alias dictionary",flush=True)

    async def load():
        try:
            app.state.model = await asyncio.get_running_loop().run_in_executor(pool, Tagger)
        except Exception as exc:
            # Show the failing local stage without logging environment values or signed download URLs.
            frame = traceback.extract_tb(exc.__traceback__)[-1]
            print(f"Model startup: {type(exc).__name__} at {Path(frame.filename).name}:{frame.lineno}", flush=True)
            app.state.error = "模型加载失败：" + type(exc).__name__ + "。检查镜像与模型缓存后重启服务。"
    startup = asyncio.create_task(load())
    app.state.learning = learning_api.Service()
    await app.state.learning.start(tagger.STATE)
    try:
        yield
    finally:
        app.state.learning.pool.shutdown(wait=True)
        await startup
        pool.shutdown(wait=True)


app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)


class BodyLimit:
    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http" or scope["method"] != "POST":
            return await self.app(scope, receive, send)
        total = 0
        limit = MAX_BYTES * (2 if scope["path"] == "/api/compare" else 1)

        async def bounded():
            nonlocal total
            event = await receive()
            total += len(event.get("body", b""))
            if total > limit + 65536:
                raise HTTPException(413, "图片超过 8 MB")
            return event
        return await self.app(scope, bounded, send)


app.add_middleware(BodyLimit)


def authorize(request):
    value = request.headers.get("authorization", "").encode("utf-8")
    if not hmac.compare_digest(value, b"Bearer " + app.state.token):
        raise HTTPException(401, "连接口令无效")


learning_api.register(app, authorize)


@app.get("/")
def index():
    return FileResponse(HERE / "static" / "index.html", headers={"Cache-Control": "no-store"})


@app.get("/health")
async def health(request: Request, inventory: bool = False):
    authorize(request)
    state = "error" if app.state.error else "ready" if app.state.model else "loading"
    response = dict(service="wujiemeng", api_version=1, status=state, model=REPO, revision=REV,
                    mirror=MIRROR, detail=app.state.error, profile_revision=PROFILE_REVISION)
    response["learning"] = await app.state.learning.health()
    response["evolution"] = dict(contract="evolution-v1", max_candidates=10,
                                 paired=PAIRED, catalog=response["learning"]["ready"])
    if hasattr(composer,"fusion"):
        response["fusion"]=dict(contract="fusion-v1", axes=composer.FUSION_AXES, max_depth=3,
                                regional_artists=PAIRED, aliases=len(app.state.aliases),
                                memory=response["learning"]["ready"])
    if inventory:
        response["models"], response["notices"] = await asyncio.to_thread(list_models, app.state.model, state)
    return JSONResponse(response, headers={"Cache-Control": "no-store"})


async def inference_job(app, fn, *args):
    # Keep a slot until a disconnected client’s CPU job has really left the pool.
    job = asyncio.get_running_loop().run_in_executor(app.state.pool, fn, *args)
    try:
        return await asyncio.shield(job)
    except asyncio.CancelledError:
        app.state.active += 1
        def release(done):
            app.state.active -= 1
            if not done.cancelled():
                done.exception()
        job.add_done_callback(release)
        raise


@app.post("/api/predict")
async def inference(request: Request, top_k: int = Query(10, ge=3, le=15),
                    threshold: float = Query(.35, ge=0, le=1),
                    refiner: Literal["tipo", "vlm"] = "tipo",
                    fusion_depth: int = Query(0, ge=0, le=3),
                    candidate_count: int = Query(3, ge=3, le=10),
                    artist_threshold: float = Query(.10, ge=0, le=1),
                    artist_top_k: int = Query(5, ge=1, le=15), target_nai_model: str = Query("", max_length=96)):
    authorize(request)
    if app.state.model is None:
        raise HTTPException(503, app.state.error or "模型正在首次加载")
    if app.state.active >= 2:
        raise HTTPException(429, "服务忙，请稍后再试", headers={"Retry-After": "3"})
    app.state.active += 1
    started = time.monotonic()
    try:
        content_type = request.headers.get("content-type", "").split(";")[0]
        if content_type == "multipart/form-data":
            async with request.form(max_files=1, max_fields=3) as form:
                file = form.get("file")
                if not isinstance(file, UploadFile):
                    raise HTTPException(422, "缺少图片字段 file")
                raw = await file.read(MAX_BYTES + 1)
        elif content_type in ("image/jpeg", "image/png", "image/webp", "application/octet-stream"):
            raw = await request.body()
        else:
            raise HTTPException(415, "请选择 JPG、PNG 或 WebP 图片")
        if len(raw) > MAX_BYTES:
            raise HTTPException(413, "图片超过 8 MB")
        if not raw:
            raise HTTPException(422, "图片为空")
        result = await inference_job(app, predict, app.state.model, raw,
                                                                 top_k, threshold, target_nai_model, app.state.artists,
                                                                 artist_threshold, artist_top_k, refiner, candidate_count)
        if fusion_depth and hasattr(composer,"fusion"):
            try:
                result["fusion"] = await inference_job(app, composer.fusion, app.state.model, raw, fusion_depth,
                                                       result.get("artist_candidates",[]),app.state.aliases)
            except (ValueError,RuntimeError,OSError):
                result["fusion_status"]="unavailable"
        return JSONResponse(dict(result, profile_revision=PROFILE_REVISION, request_id=str(uuid4()), elapsed_ms=round(1000 * (time.monotonic()-started))),
                            headers={"Cache-Control": "no-store"})
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc
    finally:
        app.state.active -= 1

@app.post("/api/compare")
async def compare_images(request: Request, fusion_depth:int=Query(0,ge=0,le=3)):
    authorize(request)
    if not PAIRED:
        raise HTTPException(409, "请在服务器启用 Camie v2 + Kaloscope 2.0")
    if app.state.model is None:
        raise HTTPException(503, app.state.error or "模型正在加载")
    if app.state.active >= 2:
        raise HTTPException(429, "服务忙，请稍后再试", headers={"Retry-After": "3"})
    if not request.headers.get("content-type", "").startswith("multipart/form-data"):
        raise HTTPException(415, "对比需要两张图片")
    app.state.active += 1
    try:
        pair = []
        async with request.form(max_files=2, max_fields=0) as form:
            for name in ("reference", "generated"):
                image = form.get(name)
                if not isinstance(image, UploadFile):
                    raise HTTPException(422, "缺少图片 " + name)
                raw = await image.read(MAX_BYTES + 1)
                if not raw:
                    raise HTTPException(422, "图片为空")
                if len(raw) > MAX_BYTES:
                    raise HTTPException(413, "单张图片超过 8 MB")
                pair.append(raw)
        report = await inference_job(app, composer.compare, app.state.model, *pair)
        if fusion_depth and hasattr(composer,"regional_delta"):
            report["regional_delta"] = await inference_job(app,composer.regional_delta,*pair)
            if hasattr(composer, "regional_points"):
                report["regional_delta_points"] = composer.regional_points(report["regional_delta"])
        return JSONResponse(report, headers={"Cache-Control": "no-store"})
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc
    finally:
        app.state.active -= 1
