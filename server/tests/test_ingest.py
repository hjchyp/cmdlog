from conftest import make_record, post_batch


def test_basic_ingest(client):
    r = post_batch(client, [make_record("echo one"), make_record("echo two")])
    assert r.status_code == 200
    assert r.json() == {"accepted": 2, "duplicates": 0, "skipped": 0}
    h = client.get("/api/v1/health").json()
    assert h["commands"] == 2 and h["ok"] is True


def test_dedup_on_resend(client):
    batch = [make_record("echo dedup-me")]
    post_batch(client, batch)
    r2 = post_batch(client, batch)
    assert r2.json()["duplicates"] == 1
    assert r2.json()["accepted"] == 0
    assert client.get("/api/v1/health").json()["commands"] == 1


def test_skips_malformed_lines(client):
    import json
    lines = [
        "not-json-at-all",
        '{"client_msg_id": "x"}',  # missing required fields
        json.dumps(make_record("echo ok")),
    ]
    r = client.post("/api/v1/ingest", content="\n".join(lines))
    body = r.json()
    assert body["skipped"] == 2 and body["accepted"] == 1


def test_bad_field_types_skipped(client):
    rec = make_record("echo t", exit_code="not-an-int")
    r = post_batch(client, [rec])
    assert r.json()["skipped"] == 1


def test_private_key_hard_drop(client):
    rec = make_record("cat -----BEGIN OPENSSH PRIVATE KEY----- abc")
    r = post_batch(client, [rec])
    assert r.json()["skipped"] == 1
    assert client.get("/api/v1/health").json()["commands"] == 0


def test_server_side_redaction(client):
    rec = make_record("mysql -u root password=hunter2 --token abc123")
    post_batch(client, [rec])
    items = client.get("/api/v1/search", params={"q": "mysql"}).json()["items"]
    assert len(items) == 1
    cmd = items[0]["command"]
    assert "hunter2" not in cmd and "abc123" not in cmd
    assert "«redacted»" in cmd


def test_command_truncated(client):
    rec = make_record("x" * 20000)
    post_batch(client, [rec])
    items = client.get("/api/v1/search", params={"q": "xxx"}).json()["items"]
    assert len(items) == 1
    assert len(items[0]["command"]) < 20000
    assert items[0]["command"].endswith("…[truncated]")


def test_batch_too_many_lines(client):
    recs = [make_record(f"echo {i}") for i in range(1001)]
    r = post_batch(client, recs)
    assert r.status_code == 413


def test_stats(client):
    post_batch(client, [make_record("echo s1"), make_record("echo s2", host="other")])
    s = client.get("/api/v1/stats").json()
    assert s["total"] == 2
    assert s["today_utc"] == 2
    hosts = {h["host"]: h["count"] for h in s["by_host"]}
    assert hosts == {"testhost": 1, "other": 1}