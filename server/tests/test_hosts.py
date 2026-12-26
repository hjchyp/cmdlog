from app import hosts as hosts_mod
from conftest import make_record, post_batch


def test_extract_basic():
    assert hosts_mod.extract("ssh deploy@10.0.0.5") == [("deploy", "10.0.0.5", 22)]


def test_extract_port():
    assert hosts_mod.extract("ssh -p 2222 root@example.com") == [("root", "example.com", 2222)]


def test_extract_scp_rsync():
    assert ("user", "host", 22) in hosts_mod.extract("scp file.tar user@host:/tmp/file.tar")
    assert ("me", "myhost", 22) in hosts_mod.extract("rsync -av me@myhost:/data /backup")


def test_extract_ignores_non_ssh():
    assert hosts_mod.extract("echo user@host") == []
    assert hosts_mod.extract("git commit -m 'fix'") == []
    assert hosts_mod.extract("sudo ssh admin@dbserver") == [("admin", "dbserver", 22)]


def test_upsert_counts(client):
    post_batch(client, [
        make_record("ssh deploy@10.0.0.5", ts_utc="2026-12-20T00:00:00Z"),
        make_record("ssh deploy@10.0.0.5 again", ts_utc="2026-12-25T00:00:00Z"),
    ])
    items = client.get("/api/v1/hosts").json()["items"]
    assert len(items) == 1
    h = items[0]
    assert h["ssh_user"] == "deploy" and h["ssh_address"] == "10.0.0.5"
    assert h["hit_count"] == 2
    assert h["first_seen_ts"] == "2026-12-20T00:00:00Z"
    assert h["last_seen_ts"] == "2026-12-25T00:00:00Z"


def test_host_note(client):
    post_batch(client, [make_record("ssh root@prod-server")])
    hid = client.get("/api/v1/hosts").json()["items"][0]["id"]
    r = client.put(f"/api/v1/hosts/{hid}/note", json={"note": "生产主服务器"}).json()
    assert r["note"] == "生产主服务器"
    assert client.put("/api/v1/hosts/999999/note", json={"note": "x"}).status_code == 404