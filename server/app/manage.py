"""Admin CLI for the cmdlog server.

Usage (run from server/ with the service venv and the same CMDLOG_DATA_DIR):
  python -m app.manage create-user <username> [--password PW]
  python -m app.manage reset-password <username> [--password PW]
  python -m app.manage create-invite <username>
  python -m app.manage list-users
"""
import argparse
import secrets
import sqlite3
import sys

from . import auth, db

_PW_ALPHABET = "abcdefghjkmnpqrstuvwxyzABCDEFGHJKMNPQRSTUVWXYZ23456789"


def generate_password(length: int = 16) -> str:
    return "".join(secrets.choice(_PW_ALPHABET) for _ in range(length))


def cmd_create_user(args) -> int:
    db.init_db()
    password = args.password or generate_password()
    try:
        user = auth.create_user(args.username, password, with_invite=False)
    except (ValueError, LookupError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 1
    except sqlite3.IntegrityError:
        print("error: 用户名已被占用", file=sys.stderr)
        return 1
    print(f"username={user['username']}")
    print(f"password={password}")
    return 0


def cmd_reset_password(args) -> int:
    db.init_db()
    password = args.password or generate_password()
    try:
        ok = auth.set_password(args.username, password)
    except ValueError as e:
        print(f"error: {e}", file=sys.stderr)
        return 1
    if not ok:
        print("error: 用户不存在", file=sys.stderr)
        return 1
    print(f"username={auth.normalize_username(args.username)}")
    print(f"password={password}")
    return 0


def cmd_create_invite(args) -> int:
    db.init_db()
    name = auth.normalize_username(args.username)
    conn = db.connect()
    try:
        row = conn.execute("SELECT id FROM users WHERE username = ?", (name,)).fetchone()
    finally:
        conn.close()
    if row is None:
        print("error: 用户不存在", file=sys.stderr)
        return 1
    invite = auth.create_invite(row["id"])
    print(f"invite={invite['code']}")
    return 0


def cmd_list_users(_args) -> int:
    db.init_db()
    conn = db.connect()
    try:
        rows = conn.execute("SELECT id, username, created_at FROM users ORDER BY id").fetchall()
    finally:
        conn.close()
    for r in rows:
        print(f"{r['id']}\t{r['username']}\t{r['created_at']}")
    return 0


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(prog="python -m app.manage")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("create-user")
    p.add_argument("username")
    p.add_argument("--password", default="")
    p.set_defaults(func=cmd_create_user)

    p = sub.add_parser("reset-password")
    p.add_argument("username")
    p.add_argument("--password", default="")
    p.set_defaults(func=cmd_reset_password)

    p = sub.add_parser("create-invite")
    p.add_argument("username")
    p.set_defaults(func=cmd_create_invite)

    p = sub.add_parser("list-users")
    p.set_defaults(func=cmd_list_users)

    args = parser.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
