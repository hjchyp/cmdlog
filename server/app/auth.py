import base64
import hashlib
import hmac
import json
import os
import re
import secrets
import sqlite3
import time
from datetime import datetime, timezone

from . import config, db

SESSION_COOKIE = "cmdlog_session"
SESSION_TTL_SECONDS = 30 * 24 * 3600

USERNAME_RE = re.compile(r"^[a-z0-9][a-z0-9_.-]{2,31}$")
PASSWORD_MIN = 8
PASSWORD_MAX = 128

_INVITE_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
_INVITE_GROUPS = 3
_INVITE_GROUP_LEN = 4

_SCRYPT_N = 16384
_SCRYPT_R = 8
_SCRYPT_P = 1
_SCRYPT_DKLEN = 32

_secret_cache: dict[str, bytes] = {}
_dummy_hash: str | None = None


def _now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _b64e(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode("ascii")


def _b64d(text: str) -> bytes:
    pad = "=" * (-len(text) % 4)
    return base64.urlsafe_b64decode(text + pad)


def _scrypt(password: str, salt: bytes, n: int, r: int, p: int) -> bytes:
    return hashlib.scrypt(
        password.encode("utf-8"), salt=salt, n=n, r=r, p=p,
        dklen=_SCRYPT_DKLEN, maxmem=64 * 1024 * 1024,
    )


def hash_password(password: str) -> str:
    salt = secrets.token_bytes(16)
    dk = _scrypt(password, salt, _SCRYPT_N, _SCRYPT_R, _SCRYPT_P)
    return f"scrypt${_SCRYPT_N}${_SCRYPT_R}${_SCRYPT_P}${_b64e(salt)}${_b64e(dk)}"


def verify_password(password: str, stored: str) -> bool:
    try:
        scheme, n, r, p, salt_b64, hash_b64 = stored.split("$")
        if scheme != "scrypt":
            return False
        dk = _scrypt(password, _b64d(salt_b64), int(n), int(r), int(p))
        return hmac.compare_digest(dk, _b64d(hash_b64))
    except (ValueError, TypeError):
        return False


def _dummy_verify(password: str) -> None:
    global _dummy_hash
    if _dummy_hash is None:
        _dummy_hash = hash_password("cmdlog-dummy-password")
    verify_password(password, _dummy_hash)


def _secret() -> bytes:
    path = config.DATA_DIR / "auth_secret"
    key = str(path)
    cached = _secret_cache.get(key)
    if cached is not None:
        return cached
    try:
        raw = bytes.fromhex(path.read_text(encoding="ascii").strip())
        if len(raw) >= 16:
            _secret_cache[key] = raw
            return raw
    except (OSError, ValueError):
        pass
    raw = secrets.token_bytes(32)
    config.DATA_DIR.mkdir(parents=True, exist_ok=True)
    fd = os.open(str(path), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        os.write(fd, raw.hex().encode("ascii"))
    finally:
        os.close(fd)
    try:
        os.chmod(path, 0o600)
    except OSError:
        pass
    _secret_cache[key] = raw
    return raw


def create_token(user_id: int, username: str, ttl_seconds: int = SESSION_TTL_SECONDS) -> str:
    payload = {"uid": user_id, "u": username, "exp": int(time.time()) + ttl_seconds}
    payload_b64 = _b64e(json.dumps(payload, separators=(",", ":")).encode("utf-8"))
    sig = hmac.new(_secret(), payload_b64.encode("ascii"), hashlib.sha256).digest()
    return payload_b64 + "." + _b64e(sig)


def verify_token(token: str) -> dict | None:
    if not token or "." not in token:
        return None
    payload_b64, sig_b64 = token.rsplit(".", 1)
    expected = hmac.new(_secret(), payload_b64.encode("ascii"), hashlib.sha256).digest()
    try:
        sig = _b64d(sig_b64)
    except ValueError:
        return None
    if not hmac.compare_digest(sig, expected):
        return None
    try:
        payload = json.loads(_b64d(payload_b64).decode("utf-8"))
    except (ValueError, UnicodeDecodeError):
        return None
    if not isinstance(payload, dict):
        return None
    if int(payload.get("exp", 0)) < int(time.time()):
        return None
    return payload


def normalize_username(username: str) -> str:
    return (username or "").strip().lower()


def validate_username(username: str) -> None:
    if not USERNAME_RE.match(username):
        raise ValueError("用户名需为 3–32 位小写字母、数字或 _ . -，且以字母或数字开头")


def validate_password(password: str) -> None:
    if not isinstance(password, str) or not (PASSWORD_MIN <= len(password) <= PASSWORD_MAX):
        raise ValueError(f"密码长度需为 {PASSWORD_MIN}–{PASSWORD_MAX} 位")


def normalize_invite_code(code: str) -> str:
    return re.sub(r"[^A-Za-z0-9]", "", code or "").upper()


def _new_invite_code() -> str:
    return "".join(secrets.choice(_INVITE_ALPHABET) for _ in range(_INVITE_GROUPS * _INVITE_GROUP_LEN))


def format_invite_code(code: str) -> str:
    return "-".join(code[i:i + _INVITE_GROUP_LEN] for i in range(0, len(code), _INVITE_GROUP_LEN))


def _user_public(row: sqlite3.Row) -> dict:
    return {"id": row["id"], "username": row["username"], "created_at": row["created_at"]}


def get_user_by_id(conn: sqlite3.Connection, user_id: int) -> dict | None:
    row = conn.execute("SELECT id, username, created_at FROM users WHERE id = ?", (user_id,)).fetchone()
    return _user_public(row) if row else None


def authenticate(username: str, password: str) -> dict | None:
    name = normalize_username(username)
    conn = db.connect()
    try:
        row = conn.execute(
            "SELECT id, username, password_hash, created_at FROM users WHERE username = ?", (name,)
        ).fetchone()
    finally:
        conn.close()
    if row is None:
        _dummy_verify(password or "")
        return None
    if not verify_password(password or "", row["password_hash"]):
        return None
    return _user_public(row)


def create_user(username: str, password: str, invite_code: str | None = None, *, with_invite: bool = True) -> dict:
    """Create a user. When with_invite is True the invite_code must be a valid unused invite."""
    name = normalize_username(username)
    validate_username(name)
    validate_password(password)
    code = normalize_invite_code(invite_code or "")
    if with_invite and not code:
        raise ValueError("请填写邀请码")

    conn = db.connect()
    try:
        conn.execute("BEGIN IMMEDIATE")
        if with_invite:
            invite = conn.execute(
                "SELECT id FROM invites WHERE code = ? AND used_by IS NULL", (code,)
            ).fetchone()
            if invite is None:
                conn.rollback()
                raise ValueError("邀请码无效或已被使用")
        exists = conn.execute("SELECT 1 FROM users WHERE username = ?", (name,)).fetchone()
        if exists is not None:
            conn.rollback()
            raise LookupError("用户名已被占用")
        now = _now_iso()
        cur = conn.execute(
            "INSERT INTO users(username, password_hash, created_at) VALUES (?, ?, ?)",
            (name, hash_password(password), now),
        )
        user_id = cur.lastrowid
        if with_invite:
            upd = conn.execute(
                "UPDATE invites SET used_by = ?, used_at = ? WHERE id = ? AND used_by IS NULL",
                (user_id, now, invite["id"]),
            )
            if upd.rowcount != 1:
                conn.rollback()
                raise ValueError("邀请码无效或已被使用")
        conn.commit()
        return {"id": user_id, "username": name, "created_at": now}
    except (ValueError, LookupError):
        raise
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()


def set_password(username: str, password: str) -> bool:
    name = normalize_username(username)
    validate_password(password)
    conn = db.connect()
    try:
        cur = conn.execute(
            "UPDATE users SET password_hash = ? WHERE username = ?",
            (hash_password(password), name),
        )
        conn.commit()
        return cur.rowcount == 1
    finally:
        conn.close()


def create_invite(user_id: int) -> dict:
    conn = db.connect()
    try:
        now = _now_iso()
        for _ in range(8):
            code = _new_invite_code()
            try:
                cur = conn.execute(
                    "INSERT INTO invites(code, created_by, created_at) VALUES (?, ?, ?)",
                    (code, user_id, now),
                )
                conn.commit()
                return {"id": cur.lastrowid, "code": format_invite_code(code), "created_at": now, "used_by": None, "used_at": None}
            except sqlite3.IntegrityError:
                conn.rollback()
        raise RuntimeError("could not generate a unique invite code")
    finally:
        conn.close()


def list_invites(created_by: int) -> list[dict]:
    conn = db.connect()
    try:
        rows = conn.execute(
            """
            SELECT i.id, i.code, i.created_at, i.used_at, u.username AS used_by
            FROM invites i
            LEFT JOIN users u ON u.id = i.used_by
            WHERE i.created_by = ?
            ORDER BY i.id DESC
            """,
            (created_by,),
        ).fetchall()
        return [
            {
                "id": r["id"],
                "code": format_invite_code(r["code"]),
                "created_at": r["created_at"],
                "used_by": r["used_by"],
                "used_at": r["used_at"],
            }
            for r in rows
        ]
    finally:
        conn.close()


def user_from_request(request) -> dict | None:
    token = request.cookies.get(SESSION_COOKIE)
    if not token:
        return None
    payload = verify_token(token)
    if payload is None:
        return None
    try:
        uid = int(payload.get("uid", 0))
    except (TypeError, ValueError):
        return None
    conn = db.connect()
    try:
        return get_user_by_id(conn, uid)
    finally:
        conn.close()
