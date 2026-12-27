from conftest import TEST_PASSWORD, TEST_USER, make_record, post_batch

from app import auth, db


def _new_invite(client) -> str:
    r = client.post("/api/v1/invites")
    assert r.status_code == 200, r.text
    return r.json()["invite"]["code"]


def test_unauthenticated_api_returns_401(anon_client):
    for path in ("/api/v1/search", "/api/v1/stats", "/api/v1/favorites", "/api/v1/hosts",
                 "/api/v1/auth/me", "/api/v1/invites"):
        r = anon_client.get(path)
        assert r.status_code == 401, path
    assert anon_client.post("/api/v1/invites").status_code == 401


def test_unauthenticated_pages_redirect_to_login(anon_client):
    for path in ("/", "/favorites", "/hosts", "/account"):
        r = anon_client.get(path, follow_redirects=False)
        assert r.status_code == 302, path
        assert r.headers["location"] == "/login"
    r = anon_client.get("/login")
    assert r.status_code == 200
    assert "cmdlog" in r.text
    assert anon_client.get("/register").status_code == 200


def test_public_endpoints_without_login(anon_client):
    assert anon_client.get("/api/v1/health").status_code == 200
    r = post_batch(anon_client, [make_record("echo public")])
    assert r.status_code == 200
    assert r.json()["accepted"] == 1
    assert anon_client.get("/static/style.css").status_code == 200
    icon = anon_client.get("/static/img/icon.png")
    assert icon.status_code == 200
    assert icon.headers["content-type"] == "image/png"
    assert anon_client.get("/favicon.ico").status_code == 200


def test_login_wrong_credentials(anon_client):
    r = anon_client.post("/api/v1/auth/login", json={"username": "nobody", "password": "whatever-123"})
    assert r.status_code == 401
    auth.create_user(TEST_USER, TEST_PASSWORD, with_invite=False)
    r = anon_client.post("/api/v1/auth/login", json={"username": TEST_USER, "password": "wrong-password"})
    assert r.status_code == 401
    r = anon_client.post("/api/v1/auth/login", json={"username": TEST_USER, "password": TEST_PASSWORD})
    assert r.status_code == 200
    assert r.json()["user"]["username"] == TEST_USER


def test_authenticated_client_can_search(client):
    r = post_batch(client, [make_record("echo authed")])
    assert r.status_code == 200
    r = client.get("/api/v1/search", params={"q": "authed"})
    assert r.status_code == 200
    assert r.json()["total"] == 1
    assert client.get("/").status_code == 200
    r = client.get("/login", follow_redirects=False)
    assert r.status_code == 302
    assert r.headers["location"] == "/"


def test_logout_clears_session(client):
    assert client.get("/api/v1/auth/me").status_code == 200
    assert client.post("/api/v1/auth/logout").status_code == 200
    assert client.get("/api/v1/auth/me").status_code == 401


def test_register_requires_valid_invite(anon_client):
    r = anon_client.post("/api/v1/auth/register", json={
        "username": "alice", "password": "alice-password-1", "invite_code": "",
    })
    assert r.status_code == 400
    r = anon_client.post("/api/v1/auth/register", json={
        "username": "alice", "password": "alice-password-1", "invite_code": "AAAA-BBBB-CCCC",
    })
    assert r.status_code == 400


def test_invite_register_single_use(client, anon_client):
    code = _new_invite(client)
    r = anon_client.post("/api/v1/auth/register", json={
        "username": "Alice", "password": "alice-password-1", "invite_code": code.lower(),
    })
    assert r.status_code == 201, r.text
    assert r.json()["user"]["username"] == "alice"
    me = anon_client.get("/api/v1/auth/me")
    assert me.status_code == 200
    assert me.json()["user"]["username"] == "alice"

    r2 = anon_client.post("/api/v1/auth/logout")
    assert r2.status_code == 200
    r3 = anon_client.post("/api/v1/auth/register", json={
        "username": "bob", "password": "bob-password-1", "invite_code": code,
    })
    assert r3.status_code == 400

    items = client.get("/api/v1/invites").json()["items"]
    assert len(items) == 1
    assert items[0]["code"] == code
    assert items[0]["used_by"] == "alice"
    assert items[0]["used_at"]


def test_register_username_taken_keeps_invite_unused(client, anon_client):
    code = _new_invite(client)
    r = anon_client.post("/api/v1/auth/register", json={
        "username": TEST_USER, "password": "some-password-1", "invite_code": code,
    })
    assert r.status_code == 409
    r = anon_client.post("/api/v1/auth/register", json={
        "username": "charlie", "password": "some-password-1", "invite_code": code,
    })
    assert r.status_code == 201


def test_register_validation(client, anon_client):
    code = _new_invite(client)
    for username, password in (("ab", "valid-password-1"), ("has space", "valid-password-1"), ("okname", "short")):
        r = anon_client.post("/api/v1/auth/register", json={
            "username": username, "password": password, "invite_code": code,
        })
        assert r.status_code == 400, (username, password)
    r = anon_client.post("/api/v1/auth/register", json={
        "username": "okname", "password": "valid-password-1", "invite_code": code,
    })
    assert r.status_code == 201


def test_invites_are_per_user(client, anon_client):
    code = _new_invite(client)
    anon_client.post("/api/v1/auth/register", json={
        "username": "alice", "password": "alice-password-1", "invite_code": code,
    })
    assert anon_client.get("/api/v1/invites").json()["items"] == []
    anon_client.post("/api/v1/invites")
    codes = [i["code"] for i in anon_client.get("/api/v1/invites").json()["items"]]
    assert len(codes) == 1
    owner_codes = [i["code"] for i in client.get("/api/v1/invites").json()["items"]]
    assert codes[0] not in owner_codes


def test_password_is_hashed_and_token_tamper_rejected(anon_client):
    auth.create_user("hashed", "hashed-password-1", with_invite=False)
    conn = db.connect()
    try:
        row = conn.execute("SELECT password_hash FROM users WHERE username = 'hashed'").fetchone()
    finally:
        conn.close()
    assert row["password_hash"].startswith("scrypt$")
    assert "hashed-password-1" not in row["password_hash"]
    assert auth.verify_password("hashed-password-1", row["password_hash"])
    assert not auth.verify_password("wrong-password-1", row["password_hash"])

    token = auth.create_token(1, "hashed")
    assert auth.verify_token(token)["u"] == "hashed"
    assert auth.verify_token(token + "x") is None
    assert auth.verify_token("garbage") is None
    anon_client.cookies.set(auth.SESSION_COOKIE, token + "x")
    assert anon_client.get("/api/v1/auth/me").status_code == 401


def test_cookie_secure_flag_follows_https(anon_client):
    auth.create_user(TEST_USER, TEST_PASSWORD, with_invite=False)
    r = anon_client.post("/api/v1/auth/login", json={"username": TEST_USER, "password": TEST_PASSWORD})
    cookie = r.headers.get("set-cookie", "")
    assert "httponly" in cookie.lower()
    assert "samesite=lax" in cookie.lower()
    assert "secure" not in cookie.lower()
    r2 = anon_client.post(
        "/api/v1/auth/login",
        json={"username": TEST_USER, "password": TEST_PASSWORD},
        headers={"X-Forwarded-Proto": "https"},
    )
    assert "secure" in r2.headers.get("set-cookie", "").lower()
