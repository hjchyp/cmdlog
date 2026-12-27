from fastapi import APIRouter, HTTPException, Request, Response
from fastapi.responses import JSONResponse
from pydantic import BaseModel

from . import auth

router = APIRouter()


class LoginIn(BaseModel):
    username: str = ""
    password: str = ""


class RegisterIn(BaseModel):
    username: str = ""
    password: str = ""
    invite_code: str = ""


def _is_https(request: Request) -> bool:
    proto = (request.headers.get("x-forwarded-proto") or "").split(",")[0].strip().lower()
    return request.url.scheme == "https" or proto == "https"


def _set_session(request: Request, response: Response, user: dict) -> None:
    token = auth.create_token(user["id"], user["username"])
    response.set_cookie(
        key=auth.SESSION_COOKIE,
        value=token,
        max_age=auth.SESSION_TTL_SECONDS,
        path="/",
        httponly=True,
        samesite="lax",
        secure=_is_https(request),
    )


def _require_user(request: Request) -> dict:
    user = getattr(request.state, "user", None)
    if user is None:
        raise HTTPException(status_code=401, detail="未登录")
    return user


@router.post("/api/v1/auth/login")
def login(body: LoginIn, request: Request):
    username = body.username.strip()
    if not username or not body.password:
        raise HTTPException(status_code=400, detail="请输入用户名和密码")
    user = auth.authenticate(username, body.password)
    if user is None:
        raise HTTPException(status_code=401, detail="用户名或密码错误")
    resp = JSONResponse({"user": user})
    _set_session(request, resp, user)
    return resp


@router.post("/api/v1/auth/register")
def register(body: RegisterIn, request: Request):
    try:
        user = auth.create_user(body.username, body.password, body.invite_code)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    except LookupError as e:
        raise HTTPException(status_code=409, detail=str(e))
    resp = JSONResponse({"user": user}, status_code=201)
    _set_session(request, resp, user)
    return resp


@router.post("/api/v1/auth/logout")
def logout(request: Request):
    resp = JSONResponse({"ok": True})
    resp.delete_cookie(
        key=auth.SESSION_COOKIE,
        path="/",
        httponly=True,
        samesite="lax",
        secure=_is_https(request),
    )
    return resp


@router.get("/api/v1/auth/me")
def me(request: Request):
    return {"user": _require_user(request)}


@router.get("/api/v1/invites")
def list_invites(request: Request):
    user = _require_user(request)
    return {"items": auth.list_invites(user["id"])}


@router.post("/api/v1/invites")
def create_invite(request: Request):
    user = _require_user(request)
    return {"invite": auth.create_invite(user["id"])}
