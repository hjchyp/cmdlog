import re

TOOL_RE = re.compile(r"(?:^|[\s;&|(])(?:sudo\s+)?(?:ssh|scp|sftp|rsync|ssh-copy-id)\s")
USERHOST_RE = re.compile(r"(?<![\w.@-])([A-Za-z_][\w.-]*)@([\w.-]+)")
PORT_RE = re.compile(r"(?:^|\s)(?:-p|-P)\s+(\d{1,5})(?=\s|$)")


def extract(command: str):
    """Best-effort: pull (user, address, port) triples out of ssh/scp/rsync commands."""
    if not TOOL_RE.search(command):
        return []
    m = PORT_RE.search(command)
    port = int(m.group(1)) if m else 22
    seen = set()
    out = []
    for um in USERHOST_RE.finditer(command):
        user = um.group(1)
        address = um.group(2).rstrip(".").lower()
        key = (user, address, port)
        if key in seen:
            continue
        seen.add(key)
        out.append(key)
    return out


def upsert(conn, user: str, address: str, port: int, ts: str) -> None:
    conn.execute(
        "INSERT INTO hosts(ssh_user, ssh_address, ssh_port, first_seen_ts, last_seen_ts, hit_count)"
        " VALUES (?, ?, ?, ?, ?, 1)"
        " ON CONFLICT(ssh_user, ssh_address, ssh_port)"
        " DO UPDATE SET last_seen_ts=excluded.last_seen_ts, hit_count=hit_count+1",
        (user, address, port, ts, ts),
    )