from conftest import make_record, post_batch


def seed(client):
    post_batch(client, [
        make_record("sudo systemctl restart nginx", host="web1", platform="linux",
                   ts_utc="2026-12-20T08:00:00Z"),
        make_record("docker ps -a", host="web1", platform="linux",
                   ts_utc="2026-12-24T09:00:00Z"),
        make_record("Get-Process chrome", host="winbox", platform="windows",
                   shell="powershell", ts_utc="2026-12-25T10:00:00Z"),
    ])


def test_q_search(client):
    seed(client)
    items = client.get("/api/v1/search", params={"q": "nginx"}).json()["items"]
    assert len(items) == 1
    assert items[0]["command"] == "sudo systemctl restart nginx"
    assert items[0]["host"] == "web1"
    assert items[0]["tags"] == [] and items[0]["note"] is None and items[0]["favorite"] is None


def test_q_search_case_insensitive(client):
    seed(client)
    assert client.get("/api/v1/search", params={"q": "NGINX"}).json()["total"] == 1


def test_q_multi_token_and(client):
    seed(client)
    assert client.get("/api/v1/search", params={"q": "systemctl nginx"}).json()["total"] == 1
    assert client.get("/api/v1/search", params={"q": "systemctl chrome"}).json()["total"] == 0


def test_filter_host_and_platform(client):
    seed(client)
    r = client.get("/api/v1/search", params={"host": "web1"}).json()
    assert r["total"] == 2
    r = client.get("/api/v1/search", params={"platform": "windows"}).json()
    assert r["total"] == 1
    r = client.get("/api/v1/search", params={"shell": "powershell"}).json()
    assert r["total"] == 1


def test_filter_tag(client):
    seed(client)
    cid = client.get("/api/v1/search", params={"q": "docker"}).json()["items"][0]["id"]
    client.post(f"/api/v1/commands/{cid}/tags", json={"tag": "containers"})
    r = client.get("/api/v1/search", params={"tag": "containers"}).json()
    assert r["total"] == 1 and r["items"][0]["tags"] == ["containers"]


def test_since_until(client):
    seed(client)
    r = client.get("/api/v1/search", params={"since": "2026-12-24T00:00:00Z"}).json()
    assert r["total"] == 2
    r = client.get("/api/v1/search", params={"until": "2026-12-24"}).json()
    assert r["total"] == 2  # inclusive of the whole day
    r = client.get("/api/v1/search",
                   params={"since": "2026-12-24", "until": "2026-12-25"}).json()
    assert r["total"] == 2


def test_pagination(client):
    seed(client)
    r = client.get("/api/v1/search", params={"limit": 2, "offset": 0}).json()
    assert r["total"] == 3 and len(r["items"]) == 2
    r2 = client.get("/api/v1/search", params={"limit": 2, "offset": 2}).json()
    assert len(r2["items"]) == 1
    ids1 = {it["id"] for it in r["items"]}
    ids2 = {it["id"] for it in r2["items"]}
    assert not (ids1 & ids2)


def test_command_detail(client):
    seed(client)
    cid = client.get("/api/v1/search", params={"q": "docker"}).json()["items"][0]["id"]
    d = client.get(f"/api/v1/commands/{cid}").json()
    assert d["command"] == "docker ps -a"
    assert client.get("/api/v1/commands/999999").status_code == 404