from datetime import datetime, timedelta, timezone

from fastapi import APIRouter, HTTPException
from pydantic import BaseModel

from . import config, db
from .db import fts_available
from .routes import attach_extras

router = APIRouter()


class TagIn(BaseModel):
    tag: str


class NoteIn(BaseModel):
    text: str


class FavIn(BaseModel):
    alias: str = ""
    note: str = ""


class FavUpdate(BaseModel):
    alias: str | None = None
    note: str | None = None


class HostNoteIn(BaseModel):
    note: str


def _now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _clean_tag(tag: str) -> str:
    tag = tag.strip()
    if not tag or len(tag) > config.MAX_TAG_LEN or "\n" in tag or "\r" in tag:
        raise HTTPException(status_code=400, detail="invalid tag")
    return tag


def _command_exists(conn, cmd_id: int) -> None:
    if conn.execute("SELECT 1 FROM commands WHERE id = ?", (cmd_id,)).fetchone() is None:
        raise HTTPException(status_code=404, detail="command not found")


def _tags_of(conn, cmd_id: int):
    return [r["tag"] for r in conn.execute(
        "SELECT tag FROM tags WHERE command_id = ? ORDER BY id", (cmd_id,))]


@router.post("/api/v1/commands/{cmd_id}/tags")
def add_tag(cmd_id: int, body: TagIn):
    tag = _clean_tag(body.tag)
    conn = db.connect()
    try:
        _command_exists(conn, cmd_id)
        conn.execute(
            "INSERT OR IGNORE INTO tags(command_id, tag, created_at) VALUES (?, ?, ?)",
            (cmd_id, tag, _now_iso()),
        )
        conn.commit()
        return {"tags": _tags_of(conn, cmd_id)}
    finally:
        conn.close()


@router.delete("/api/v1/commands/{cmd_id}/tags/{tag}")
def remove_tag(cmd_id: int, tag: str):
    conn = db.connect()
    try:
        _command_exists(conn, cmd_id)
        conn.execute("DELETE FROM tags WHERE command_id = ? AND tag = ?", (cmd_id, tag))
        conn.commit()
        return {"tags": _tags_of(conn, cmd_id)}
    finally:
        conn.close()


@router.put("/api/v1/commands/{cmd_id}/note")
def set_note(cmd_id: int, body: NoteIn):
    if len(body.text) > config.MAX_NOTE_LEN:
        raise HTTPException(status_code=400, detail="note too long")
    conn = db.connect()
    try:
        _command_exists(conn, cmd_id)
        conn.execute(
            "INSERT INTO notes(command_id, text, updated_at) VALUES (?, ?, ?)"
            " ON CONFLICT(command_id) DO UPDATE SET text=excluded.text, updated_at=excluded.updated_at",
            (cmd_id, body.text, _now_iso()),
        )
        conn.commit()
        return {"note": body.text}
    finally:
        conn.close()


@router.delete("/api/v1/commands/{cmd_id}/note")
def clear_note(cmd_id: int):
    conn = db.connect()
    try:
        _command_exists(conn, cmd_id)
        conn.execute("DELETE FROM notes WHERE command_id = ?", (cmd_id,))
        conn.commit()
        return {"note": None}
    finally:
        conn.close()


@router.post("/api/v1/commands/{cmd_id}/favorite")
def add_favorite(cmd_id: int, body: FavIn):
    if len(body.alias) > config.MAX_ALIAS_LEN or len(body.note) > config.MAX_NOTE_LEN:
        raise HTTPException(status_code=400, detail="alias or note too long")
    conn = db.connect()
    try:
        _command_exists(conn, cmd_id)
        conn.execute(
            "INSERT INTO favorites(command_id, alias, note, added_ts) VALUES (?, ?, ?, ?)"
            " ON CONFLICT(command_id) DO UPDATE SET"
            " alias=CASE WHEN excluded.alias<>'' THEN excluded.alias ELSE favorites.alias END,"
            " note=CASE WHEN excluded.note<>'' THEN excluded.note ELSE favorites.note END",
            (cmd_id, body.alias, body.note, _now_iso()),
        )
        conn.commit()
        row = conn.execute(
            "SELECT id, command_id, alias, note, added_ts FROM favorites WHERE command_id = ?",
            (cmd_id,),
        ).fetchone()
        return {"favorite": dict(row)}
    finally:
        conn.close()


@router.delete("/api/v1/commands/{cmd_id}/favorite")
def remove_favorite(cmd_id: int):
    conn = db.connect()
    try:
        cur = conn.execute("DELETE FROM favorites WHERE command_id = ?", (cmd_id,))
        conn.commit()
        return {"removed": cur.rowcount > 0}
    finally:
        conn.close()


@router.put("/api/v1/favorites/{fav_id}")
def update_favorite(fav_id: int, body: FavUpdate):
    if body.alias is not None and len(body.alias) > config.MAX_ALIAS_LEN:
        raise HTTPException(status_code=400, detail="alias too long")
    if body.note is not None and len(body.note) > config.MAX_NOTE_LEN:
        raise HTTPException(status_code=400, detail="note too long")
    conn = db.connect()
    try:
        row = conn.execute("SELECT * FROM favorites WHERE id = ?", (fav_id,)).fetchone()
        if row is None:
            raise HTTPException(status_code=404, detail="favorite not found")
        alias = row["alias"] if body.alias is None else body.alias
        note = row["note"] if body.note is None else body.note
        conn.execute(
            "UPDATE favorites SET alias = ?, note = ? WHERE id = ?", (alias, note, fav_id))
        conn.commit()
        return {"favorite": dict(conn.execute(
            "SELECT id, command_id, alias, note, added_ts FROM favorites WHERE id = ?",
            (fav_id,)).fetchone())}
    finally:
        conn.close()


@router.get("/api/v1/favorites")
def list_favorites(q: str = ""):
    conn = db.connect()
    try:
        sql = (
            "SELECT f.id, f.command_id, f.alias, f.note, f.added_ts,"
            " c.ts_utc, c.host, c.uname, c.command, c.exit_code"
            " FROM favorites f JOIN commands c ON c.id = f.command_id"
        )
        params = []
        if q.strip():
            sql += " WHERE c.command LIKE ? OR f.alias LIKE ? OR f.note LIKE ?"
            params = ["%" + q + "%"] * 3
        sql += " ORDER BY f.id DESC"
        rows = conn.execute(sql, params).fetchall()
        return {"items": [dict(r) for r in rows]}
    finally:
        conn.close()


@router.get("/api/v1/hosts")
def list_hosts():
    conn = db.connect()
    try:
        rows = conn.execute(
            "SELECT * FROM hosts ORDER BY last_seen_ts DESC, hit_count DESC").fetchall()
        return {"items": [dict(r) for r in rows]}
    finally:
        conn.close()


@router.put("/api/v1/hosts/{host_id}/note")
def set_host_note(host_id: int, body: HostNoteIn):
    if len(body.note) > config.MAX_HOST_NOTE_LEN:
        raise HTTPException(status_code=400, detail="note too long")
    conn = db.connect()
    try:
        cur = conn.execute("UPDATE hosts SET note = ? WHERE id = ?", (body.note, host_id))
        conn.commit()
        if cur.rowcount == 0:
            raise HTTPException(status_code=404, detail="host not found")
        return {"note": body.note}
    finally:
        conn.close()


@router.get("/api/v1/stats")
def stats():
    now = datetime.now(timezone.utc)
    today = now.strftime("%Y-%m-%d") + "T00:00:00Z"
    week_ago = (now - timedelta(days=7)).strftime("%Y-%m-%dT%H:%M:%SZ")
    month_ago = (now - timedelta(days=30)).strftime("%Y-%m-%dT%H:%M:%SZ")
    conn = db.connect()
    try:
        total = conn.execute("SELECT COUNT(*) FROM commands").fetchone()[0]
        today_cnt = conn.execute(
            "SELECT COUNT(*) FROM commands WHERE ts_utc >= ?", (today,)).fetchone()[0]
        week_cnt = conn.execute(
            "SELECT COUNT(*) FROM commands WHERE ts_utc >= ?", (week_ago,)).fetchone()[0]
        by_host = [dict(r) for r in conn.execute(
            "SELECT host, COUNT(*) AS count FROM commands GROUP BY host ORDER BY count DESC")]
        by_day = [dict(r) for r in conn.execute(
            "SELECT substr(ts_utc, 1, 10) AS day, COUNT(*) AS count"
            " FROM commands WHERE ts_utc >= ? GROUP BY day ORDER BY day", (month_ago,))]
    finally:
        conn.close()
    return {"total": total, "today_utc": today_cnt, "week_utc": week_cnt,
            "by_host": by_host, "by_day": by_day}


@router.get("/api/v1/health")
def health():
    conn = db.connect()
    try:
        commands = conn.execute("SELECT COUNT(*) FROM commands").fetchone()[0]
        host_count = conn.execute("SELECT COUNT(*) FROM hosts").fetchone()[0]
    finally:
        conn.close()
    return {"ok": True, "version": config.VERSION, "fts": fts_available(),
            "commands": commands, "hosts": host_count}