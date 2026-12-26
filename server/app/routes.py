from fastapi import APIRouter, HTTPException

from . import config, db
from .db import fts_available

router = APIRouter()


def _expand_until(until: str) -> str:
    # A bare date (YYYY-MM-DD) means "inclusive of that whole day".
    if len(until) == 10:
        return until + "T23:59:59Z"
    return until


def attach_extras(conn, items):
    if not items:
        return items
    ids = [it["id"] for it in items]
    qs = ",".join("?" * len(ids))
    tags = {}
    for r in conn.execute(
        f"SELECT command_id, tag FROM tags WHERE command_id IN ({qs}) ORDER BY id", ids
    ):
        tags.setdefault(r["command_id"], []).append(r["tag"])
    notes = {
        r["command_id"]: r["text"]
        for r in conn.execute(
            f"SELECT command_id, text FROM notes WHERE command_id IN ({qs})", ids
        )
    }
    favs = {
        r["command_id"]: {"id": r["id"], "alias": r["alias"], "note": r["note"]}
        for r in conn.execute(
            f"SELECT id, command_id, alias, note FROM favorites WHERE command_id IN ({qs})",
            ids,
        )
    }
    for it in items:
        it["tags"] = tags.get(it["id"], [])
        it["note"] = notes.get(it["id"])
        it["favorite"] = favs.get(it["id"])
    return items


@router.get("/api/v1/search")
def search(
    q: str = "",
    host: str = "",
    tag: str = "",
    platform: str = "",
    shell: str = "",
    since: str = "",
    until: str = "",
    limit: int = 50,
    offset: int = 0,
):
    limit = max(1, min(limit, config.SEARCH_LIMIT_MAX))
    offset = max(0, offset)
    where, params = [], []
    if q.strip():
        if fts_available():
            tokens = ['"%s"*' % t for t in q.split() if t.strip('"')]
            if tokens:
                where.append(
                    "c.id IN (SELECT rowid FROM commands_fts WHERE commands_fts MATCH ?)"
                )
                params.append(" ".join(tokens))
        else:
            where.append("c.command LIKE ?")
            params.append("%" + q + "%")
    if host:
        where.append("c.host = ?")
        params.append(host)
    if tag:
        where.append(
            "EXISTS (SELECT 1 FROM tags t WHERE t.command_id = c.id AND t.tag = ?)"
        )
        params.append(tag)
    if platform:
        where.append("c.platform = ?")
        params.append(platform)
    if shell:
        where.append("c.shell = ?")
        params.append(shell)
    if since:
        where.append("c.ts_utc >= ?")
        params.append(since)
    if until:
        where.append("c.ts_utc <= ?")
        params.append(_expand_until(until))
    wsql = (" WHERE " + " AND ".join(where)) if where else ""
    conn = db.connect()
    try:
        total = conn.execute(f"SELECT COUNT(*) FROM commands c{wsql}", params).fetchone()[0]
        rows = conn.execute(
            f"SELECT c.* FROM commands c{wsql} ORDER BY c.id DESC LIMIT ? OFFSET ?",
            params + [limit, offset],
        ).fetchall()
        items = attach_extras(conn, [dict(r) for r in rows])
    finally:
        conn.close()
    return {"total": total, "limit": limit, "offset": offset, "items": items}


@router.get("/api/v1/commands/{cmd_id}")
def command_detail(cmd_id: int):
    conn = db.connect()
    try:
        row = conn.execute("SELECT * FROM commands WHERE id = ?", (cmd_id,)).fetchone()
        if row is None:
            raise HTTPException(status_code=404, detail="command not found")
        item = attach_extras(conn, [dict(row)])[0]
    finally:
        conn.close()
    return item