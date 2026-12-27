import sqlite3

from . import config

_fts_checked = False
_fts_ok = False

SCHEMA = """
CREATE TABLE IF NOT EXISTS commands (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  client_msg_id TEXT NOT NULL UNIQUE,
  ts_utc TEXT NOT NULL,
  host TEXT NOT NULL,
  uname TEXT NOT NULL,
  cwd TEXT,
  shell TEXT,
  platform TEXT,
  command TEXT NOT NULL,
  exit_code INTEGER
);
CREATE INDEX IF NOT EXISTS idx_commands_ts ON commands(ts_utc);
CREATE INDEX IF NOT EXISTS idx_commands_host ON commands(host);
CREATE TABLE IF NOT EXISTS tags (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  command_id INTEGER NOT NULL REFERENCES commands(id) ON DELETE CASCADE,
  tag TEXT NOT NULL,
  created_at TEXT NOT NULL,
  UNIQUE(command_id, tag)
);
CREATE TABLE IF NOT EXISTS notes (
  command_id INTEGER PRIMARY KEY REFERENCES commands(id) ON DELETE CASCADE,
  text TEXT NOT NULL,
  updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS favorites (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  command_id INTEGER NOT NULL UNIQUE REFERENCES commands(id) ON DELETE CASCADE,
  alias TEXT NOT NULL DEFAULT '',
  note TEXT NOT NULL DEFAULT '',
  added_ts TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS hosts (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  ssh_user TEXT NOT NULL,
  ssh_address TEXT NOT NULL,
  ssh_port INTEGER NOT NULL DEFAULT 22,
  first_seen_ts TEXT NOT NULL,
  last_seen_ts TEXT NOT NULL,
  hit_count INTEGER NOT NULL DEFAULT 1,
  note TEXT NOT NULL DEFAULT '',
  UNIQUE(ssh_user, ssh_address, ssh_port)
);
CREATE TABLE IF NOT EXISTS users (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  username TEXT NOT NULL UNIQUE,
  password_hash TEXT NOT NULL,
  created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS invites (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  code TEXT NOT NULL UNIQUE,
  created_by INTEGER NOT NULL REFERENCES users(id),
  created_at TEXT NOT NULL,
  used_by INTEGER REFERENCES users(id),
  used_at TEXT
);
CREATE INDEX IF NOT EXISTS idx_invites_created_by ON invites(created_by);
"""

FTS_SCHEMA = """
CREATE VIRTUAL TABLE IF NOT EXISTS commands_fts USING fts5(command, content=commands, content_rowid=id);
CREATE TRIGGER IF NOT EXISTS commands_fts_ai AFTER INSERT ON commands BEGIN
  INSERT INTO commands_fts(rowid, command) VALUES (new.id, new.command);
END;
"""


def connect() -> sqlite3.Connection:
    config.DATA_DIR.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(config.DB_PATH, timeout=10.0)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode=WAL")
    conn.execute("PRAGMA foreign_keys=ON")
    return conn


def fts_available() -> bool:
    global _fts_checked, _fts_ok
    if not _fts_checked:
        try:
            probe = sqlite3.connect(":memory:")
            probe.execute("CREATE VIRTUAL TABLE t USING fts5(x)")
            probe.close()
            _fts_ok = True
        except sqlite3.OperationalError:
            _fts_ok = False
        _fts_checked = True
    return _fts_ok


def init_db() -> None:
    conn = connect()
    try:
        conn.executescript(SCHEMA)
        if fts_available():
            conn.executescript(FTS_SCHEMA)
        conn.commit()
    finally:
        conn.close()


def reset_db() -> None:
    conn = connect()
    try:
        conn.executescript(
            "DROP TABLE IF EXISTS commands_fts;"
            "DROP TABLE IF EXISTS tags;"
            "DROP TABLE IF EXISTS notes;"
            "DROP TABLE IF EXISTS favorites;"
            "DROP TABLE IF EXISTS hosts;"
            "DROP TABLE IF EXISTS invites;"
            "DROP TABLE IF EXISTS users;"
            "DROP TABLE IF EXISTS commands;"
        )
        conn.commit()
    finally:
        conn.close()
    init_db()