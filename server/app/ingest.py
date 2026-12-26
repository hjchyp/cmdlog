import json

from fastapi import APIRouter, Request
from fastapi.responses import JSONResponse

from . import config, db, hosts, redact

router = APIRouter()

REQUIRED_STR_FIELDS = ("client_msg_id", "ts_utc", "host", "uname", "command")
OPTIONAL_STR_FIELDS = ("cwd", "shell", "platform")


def _validate(rec):
    if not isinstance(rec, dict):
        return None
    for k in REQUIRED_STR_FIELDS:
        v = rec.get(k)
        if not isinstance(v, str) or not v:
            return None
    for k in OPTIONAL_STR_FIELDS:
        v = rec.get(k)
        if v is not None and not isinstance(v, str):
            return None
    ec = rec.get("exit_code")
    if ec is not None:
        if not isinstance(ec, int) or isinstance(ec, bool):
            return None
        rec["exit_code"] = ec
    return rec


@router.post("/api/v1/ingest")
async def ingest(request: Request):
    body = await request.body()
    if len(body) > config.MAX_BODY_BYTES:
        return JSONResponse({"error": "body too large"}, status_code=413)
    text = body.decode("utf-8", errors="replace")
    lines = [ln for ln in text.splitlines() if ln.strip()]
    if len(lines) > config.MAX_BATCH_LINES:
        return JSONResponse({"error": "too many lines in batch"}, status_code=413)

    accepted = duplicates = skipped = 0
    conn = db.connect()
    try:
        for ln in lines:
            try:
                rec = _validate(json.loads(ln))
            except json.JSONDecodeError:
                skipped += 1
                continue
            if rec is None:
                skipped += 1
                continue
            cmd = rec["command"]
            if redact.hard_drop(cmd):
                skipped += 1
                continue
            cmd = redact.redact(cmd)
            if len(cmd) > config.MAX_COMMAND_LEN:
                cmd = cmd[: config.MAX_COMMAND_LEN] + "…[truncated]"
            cur = conn.execute(
                "INSERT OR IGNORE INTO commands"
                "(client_msg_id, ts_utc, host, uname, cwd, shell, platform, command, exit_code)"
                " VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                (
                    rec["client_msg_id"],
                    rec["ts_utc"],
                    rec["host"],
                    rec["uname"],
                    rec.get("cwd"),
                    rec.get("shell"),
                    rec.get("platform"),
                    cmd,
                    rec.get("exit_code"),
                ),
            )
            if cur.rowcount == 0:
                duplicates += 1
                continue
            accepted += 1
            for user, address, port in hosts.extract(cmd):
                hosts.upsert(conn, user, address, port, rec["ts_utc"])
        conn.commit()
    finally:
        conn.close()
    return {"accepted": accepted, "duplicates": duplicates, "skipped": skipped}