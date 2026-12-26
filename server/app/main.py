from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import FastAPI
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles

from . import config
from .annotate import router as annotate_router
from .db import init_db
from .ingest import router as ingest_router
from .routes import router as search_router

STATIC_DIR = Path(__file__).resolve().parent / "static"


@asynccontextmanager
async def lifespan(app: FastAPI):
    init_db()
    yield


app = FastAPI(title="cmdlog", version=config.VERSION, lifespan=lifespan)
app.include_router(ingest_router)
app.include_router(search_router)
app.include_router(annotate_router)


@app.get("/")
def page_index():
    return FileResponse(STATIC_DIR / "index.html")


@app.get("/favorites")
def page_favorites():
    return FileResponse(STATIC_DIR / "favorites.html")


@app.get("/hosts")
def page_hosts():
    return FileResponse(STATIC_DIR / "hosts.html")


app.mount("/static", StaticFiles(directory=STATIC_DIR), name="static")