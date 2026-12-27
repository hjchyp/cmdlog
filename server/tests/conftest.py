import json
import os
import sys
import tempfile
import uuid
from datetime import datetime, timezone
from pathlib import Path

os.environ["CMDLOG_DATA_DIR"] = tempfile.mkdtemp(prefix="cmdlog-test-")
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import pytest
from fastapi.testclient import TestClient

from app import auth, db
from app.main import app

TEST_USER = "tester"
TEST_PASSWORD = "tester-password-1"


@pytest.fixture(autouse=True)
def _fresh_db():
    db.reset_db()
    yield


@pytest.fixture()
def anon_client():
    with TestClient(app) as c:
        yield c


@pytest.fixture()
def client():
    with TestClient(app) as c:
        auth.create_user(TEST_USER, TEST_PASSWORD, with_invite=False)
        r = c.post("/api/v1/auth/login", json={"username": TEST_USER, "password": TEST_PASSWORD})
        assert r.status_code == 200, r.text
        yield c


def make_record(command="echo hello", n=None, **kw):
    rec = {
        "client_msg_id": n or str(uuid.uuid4()),
        "ts_utc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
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