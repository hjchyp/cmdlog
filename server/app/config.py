import os
from pathlib import Path

SERVER_DIR = Path(__file__).resolve().parent.parent
REPO_ROOT = SERVER_DIR.parent

DATA_DIR = Path(os.environ.get("CMDLOG_DATA_DIR", str(REPO_ROOT / "data")))
DB_PATH = Path(os.environ.get("CMDLOG_DB", str(DATA_DIR / "cmdlog.db")))

VERSION = "0.1.0"

MAX_BATCH_LINES = 1000
MAX_BODY_BYTES = 16 * 1024 * 1024
MAX_COMMAND_LEN = 8192
MAX_TAG_LEN = 32
MAX_NOTE_LEN = 4000
MAX_ALIAS_LEN = 100
MAX_HOST_NOTE_LEN = 2000
SEARCH_LIMIT_MAX = 200