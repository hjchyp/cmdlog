#!/usr/bin/env bash
# Deploy / upgrade the cmdlog server on the Linux host.
# Run as the login user (sudo is used for systemd). Idempotent.
set -euo pipefail

DEPLOY_DIR="$(cd "$(dirname "$0")" && pwd)"
SERVER_DIR="$(cd "$DEPLOY_DIR/.." && pwd)"
APP_ROOT="$(cd "$SERVER_DIR/.." && pwd)"
DATA_DIR="${CMDLOG_DATA_DIR:-$APP_ROOT/data}"
VENV_DIR="$APP_ROOT/.venv"
SERVICE_NAME="cmdlog-server"
UNIT_PATH="/etc/systemd/system/$SERVICE_NAME.service"
RUN_USER="$(id -un)"
RUN_GROUP="$(id -gn)"
HOST="127.0.0.1"
PORT="8090"

echo "== cmdlog 服务端部署 =="
echo "app:  $APP_ROOT"
echo "data: $DATA_DIR"
echo "user: $RUN_USER"

# 1. venv + dependencies
if [ ! -x "$VENV_DIR/bin/python" ]; then
  echo "创建 venv: $VENV_DIR"
  python3 -m venv "$VENV_DIR"
fi
"$VENV_DIR/bin/python" -m pip install --quiet --disable-pip-version-check -r "$SERVER_DIR/requirements.txt"
echo "依赖: $("$VENV_DIR/bin/python" -c 'import fastapi, uvicorn; print("fastapi", fastapi.__version__, "uvicorn", uvicorn.__version__)')"

# 2. data dir
mkdir -p "$DATA_DIR"
chmod 700 "$DATA_DIR"

# 3. systemd unit
TMP_UNIT="$(mktemp)"
sed -e "s|__USER__|$RUN_USER|g" -e "s|__GROUP__|$RUN_GROUP|g" \
    -e "s|__WORKDIR__|$SERVER_DIR|g" -e "s|__DATADIR__|$DATA_DIR|g" \
    -e "s|__VENV__|$VENV_DIR|g" -e "s|__HOST__|$HOST|g" -e "s|__PORT__|$PORT|g" \
    "$DEPLOY_DIR/cmdlog-server.service" > "$TMP_UNIT"
sudo install -m 644 "$TMP_UNIT" "$UNIT_PATH"
rm -f "$TMP_UNIT"
echo "已写入 $UNIT_PATH"

# 4. (re)start service
sudo systemctl daemon-reload
sudo systemctl enable "$SERVICE_NAME" >/dev/null 2>&1 || true
sudo systemctl restart "$SERVICE_NAME"

# 5. health check
ok=0
i=0
while [ "$i" -lt 15 ]; do
  sleep 1
  body="$(curl -sS -m 2 "http://$HOST:$PORT/api/v1/health" 2>/dev/null || true)"
  case "$body" in
    *'"ok":true'*|*'"ok": true'*) echo "健康检查通过: $body"; ok=1; break ;;
  esac
  i=$((i + 1))
done
if [ "$ok" -ne 1 ]; then
  echo "健康检查失败 — 查看日志: sudo journalctl -u $SERVICE_NAME -n 50 --no-pager"
  exit 1
fi

# 6. db file permissions
chmod 600 "$DATA_DIR"/cmdlog.db* 2>/dev/null || true
echo "部署完成（${SERVICE_NAME} 已启用并运行，仅监听 ${HOST}:${PORT}）"
