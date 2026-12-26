from conftest import make_record, post_batch


def one_command(client, command="sudo systemctl restart nginx"):
    post_batch(client, [make_record(command)])
    return client.get("/api/v1/search", params={"q": command.split()[-1]}).json()["items"][0]["id"]


def test_tags_lifecycle(client):
    cid = one_command(client)
    r = client.post(f"/api/v1/commands/{cid}/tags", json={"tag": "nginx"}).json()
    assert r["tags"] == ["nginx"]
    client.post(f"/api/v1/commands/{cid}/tags", json={"tag": "nginx"})  # duplicate ignored
    client.post(f"/api/v1/commands/{cid}/tags", json={"tag": "prod"})
    r = client.get(f"/api/v1/commands/{cid}").json()
    assert sorted(r["tags"]) == ["nginx", "prod"]
    r = client.delete(f"/api/v1/commands/{cid}/tags/nginx").json()
    assert r["tags"] == ["prod"]


def test_tag_validation(client):
    cid = one_command(client)
    assert client.post(f"/api/v1/commands/{cid}/tags", json={"tag": "  "}).status_code == 400
    assert client.post(f"/api/v1/commands/{cid}/tags",
                       json={"tag": "x" * 33}).status_code == 400
    assert client.post("/api/v1/commands/999999/tags", json={"tag": "ok"}).status_code == 404


def test_note_lifecycle(client):
    cid = one_command(client)
    r = client.put(f"/api/v1/commands/{cid}/note", json={"text": "先 reload 再 restart"}).json()
    assert r["note"] == "先 reload 再 restart"
    client.put(f"/api/v1/commands/{cid}/note", json={"text": "updated"})
    d = client.get(f"/api/v1/commands/{cid}").json()
    assert d["note"] == "updated"
    r = client.delete(f"/api/v1/commands/{cid}/note").json()
    assert r["note"] is None
    assert client.put(f"/api/v1/commands/{cid}/note",
                      json={"text": "x" * 4001}).status_code == 400


def test_favorite_lifecycle(client):
    cid = one_command(client)
    r = client.post(f"/api/v1/commands/{cid}/favorite",
                    json={"alias": "重启 nginx", "note": "需要 sudo"}).json()
    fav = r["favorite"]
    assert fav["alias"] == "重启 nginx" and fav["note"] == "需要 sudo"
    # re-POST without values must not wipe existing alias/note
    client.post(f"/api/v1/commands/{cid}/favorite", json={})
    d = client.get(f"/api/v1/commands/{cid}").json()
    assert d["favorite"]["alias"] == "重启 nginx"
    # PUT updates
    r = client.put(f"/api/v1/favorites/{fav['id']}", json={"note": "改了备注"}).json()
    assert r["favorite"]["note"] == "改了备注" and r["favorite"]["alias"] == "重启 nginx"
    # list
    items = client.get("/api/v1/favorites").json()["items"]
    assert len(items) == 1
    assert items[0]["command"].endswith("nginx")
    # remove
    r = client.delete(f"/api/v1/commands/{cid}/favorite").json()
    assert r["removed"] is True
    assert client.get("/api/v1/favorites").json()["items"] == []
    r = client.delete(f"/api/v1/commands/{cid}/favorite").json()
    assert r["removed"] is False


def test_favorite_404(client):
    assert client.post("/api/v1/commands/999999/favorite", json={}).status_code == 404
    assert client.put("/api/v1/favorites/999999", json={"alias": "x"}).status_code == 404


def test_favorite_list_filter(client):
    cid1 = one_command(client, "sudo systemctl restart nginx")
    cid2 = one_command(client, "docker compose up")
    client.post(f"/api/v1/commands/{cid1}/favorite", json={"alias": "nginx宝"})
    client.post(f"/api/v1/commands/{cid2}/favorite", json={"alias": "docker起"})
    r = client.get("/api/v1/favorites", params={"q": "docker"}).json()["items"]
    assert len(r) == 1 and r[0]["alias"] == "docker起"
    r = client.get("/api/v1/favorites", params={"q": "nginx宝"}).json()["items"]
    assert len(r) == 1