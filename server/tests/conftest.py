import json
import os
import sys
import tempfile
import uuid
from pathlib import Path

os.environ["CMDLOG_DATA_DIR"] = tempfile.mkdtemp(prefix="cmdlog-test-")
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import pytest
from fastapi.testclient import TestClient

from app import db
from app.main import app


@pytest.fixture(autouse=True)
def _fresh_db():
    db.reset_db()
    yield


@pytest.fixture()
def client():
    with TestClient(app) as c:
        yield c


def make_record(command="echo hello", n=None, **kw):
    rec = {
        "client_msg_id": n or str(uuid.uuid4()),
        "ts_utc": "2026-12-26T00:00:00Z",
        "host": "testhost",
        "uname": "tester",
        "cwd": "/home/tester",
        "shell": "bash",
        "platform": "linux",
        "command": command,
        "exit_code": 0,
    }
    rec.update(kw)
    return rec


def post_batch(client, records):
    body = "\n".join(json.dumps(r) for r in records)
    return client.post(
        "/api/v1/ingest",
        content=body,
        headers={"Content-Type": "application/x-ndjson"},
    )