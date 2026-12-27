from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import FastAPI, Request
from fastapi.responses import FileResponse, JSONResponse, RedirectResponse
from fastapi.staticfiles import StaticFiles

from . import auth, config
from .annotate import router as annotate_router
from .auth_routes import router as auth_router
from .db import init_db
from .ingest import router as ingest_router
from .routes import router as search_router

STATIC_DIR = Path(__file__).resolve().parent / "static"

PUBLIC_PATHS = {
    "/login",
    "/register",
    "/favicon.ico",
    "/api/v1/auth/login",
    "/api/v1/auth/register",
    "/api/v1/auth/logout",
    "/api/v1/health",
    "/api/v1/ingest",
}

SECURITY_HEADERS = {
    "X-Content-Type-Options": "nosniff",
    "X-Frame-Options": "DENY",
    "Referrer-Policy": "same-origin",
}


@asynccontextmanager
async def lifespan(app: FastAPI):
    init_db()
    yield


app = FastAPI(title="cmdlog", version=config.VERSION, lifespan=lifespan)


@app.middleware("http")
async def auth_middleware(request: Request, call_next):
    path = request.url.path
    if path.startswith("/static/"):
        response = await call_next(request)
    else:
        user = auth.user_from_request(request)
        request.state.user = user
        if user is None and path not in PUBLIC_PATHS:
            if path.startswith("/api/"):
                response = JSONResponse({"detail": "未登录"}, status_code=401)
            else:
                response = RedirectResponse(url="/login", status_code=302)
        else:
            response = await call_next(request)
    for k, v in SECURITY_HEADERS.items():
        response.headers.setdefault(k, v)
    return response


app.include_router(ingest_router)
app.include_router(search_router)
app.include_router(annotate_router)
app.include_router(auth_router)


@app.get("/favicon.ico")
def favicon():
    return FileResponse(STATIC_DIR / "img" / "icon.png", media_type="image/png")


@app.get("/login")
@app.get("/register")
def page_login(request: Request):
    if getattr(request.state, "user", None) is not None:
        return RedirectResponse(url="/", status_code=302)
    return FileResponse(STATIC_DIR / "login.html")


@app.get("/")
def page_index():
    return FileResponse(STATIC_DIR / "index.html")


@app.get("/favorites")
def page_favorites():
    return FileResponse(STATIC_DIR / "favorites.html")


@app.get("/hosts")
def page_hosts():
    return FileResponse(STATIC_DIR / "hosts.html")


@app.get("/account")
def page_account():
    return FileResponse(STATIC_DIR / "account.html")


app.mount("/static", StaticFiles(directory=STATIC_DIR), name="static")
