#!/usr/bin/env bash
# cmdlog installer for Linux / macOS / Git Bash on Windows.
# Usage: ./install.sh [--server USER@HOST] [--ssh-port 22] [--shell bash|zsh] [--yes] [--rc-file PATH]
set -u
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
DEST="$HOME/.cmdlog"
MARK="# cmdlog hook"

SERVER=""
SSH_PORT=""
SHELL_NAME=""
YES=0
RC_FILE=""

usage() {
  cat <<'EOF'
用法: ./install.sh [选项]
  --server USER@HOST   服务器 SSH 地址（如 ubuntu@***.***.***.***）；已有配置时可省略
  --ssh-port PORT      服务器 SSH 端口，默认 22
  --shell bash|zsh     为哪个 shell 安装钩子（默认按 $SHELL 自动判断）
  --rc-file PATH       指定 rc 文件（默认 bash → ~/.bashrc，zsh → ~/.zshrc）
  --yes                无人值守：不提问，检查失败时只告警继续
  -h, --help           显示帮助
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --server) SERVER="${2:-}"; shift 2 ;;
    --server=*) SERVER="${1#--server=}"; shift ;;
    --ssh-port) SSH_PORT="${2:-}"; shift 2 ;;
    --ssh-port=*) SSH_PORT="${1#--ssh-port=}"; shift ;;
    --shell) SHELL_NAME="${2:-}"; shift 2 ;;
    --shell=*) SHELL_NAME="${1#--shell=}"; shift ;;
    --rc-file) RC_FILE="${2:-}"; shift 2 ;;
    --rc-file=*) RC_FILE="${1#--rc-file=}"; shift ;;
    --yes|-y) YES=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "未知参数: $1"; usage; exit 2 ;;
  esac
done

for f in cmdlog.sh hook.bash hook.zsh cmdlog.ps1 hook.ps1; do
  [ -f "$SCRIPT_DIR/$f" ] || { echo "错误: 找不到 ${SCRIPT_DIR}/${f}（请在 cmdlog/client 目录下运行）"; exit 1; }
done

cfg_get_str() { [ -f "$DEST/config.json" ] && sed -n 's/.*"'"$1"'"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$DEST/config.json" | head -n 1; }
cfg_get_num() { [ -f "$DEST/config.json" ] && sed -n 's/.*"'"$1"'"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' "$DEST/config.json" | head -n 1; }

echo "== cmdlog 安装 =="
echo "安装目录: $DEST"

# 1. 拷贝脚本
mkdir -p "$DEST"
cp "$SCRIPT_DIR/cmdlog.sh" "$DEST/cmdlog.sh"
cp "$SCRIPT_DIR/hook.bash" "$DEST/hook.bash"
cp "$SCRIPT_DIR/hook.zsh" "$DEST/hook.zsh"
cp "$SCRIPT_DIR/cmdlog.ps1" "$DEST/cmdlog.ps1"
cp "$SCRIPT_DIR/hook.ps1" "$DEST/hook.ps1"
echo "已拷贝脚本到 $DEST"

# 2. 配置向导
EXISTING_SERVER="$(cfg_get_str server)"
EXISTING_PORT="$(cfg_get_num ssh_port)"
EXISTING_INTERVAL="$(cfg_get_num flush_interval_sec)"
EXISTING_BATCH="$(cfg_get_num batch_max)"

if [ -z "$SERVER" ]; then
  SERVER="$EXISTING_SERVER"
fi
if [ -z "$SERVER" ]; then
  if [ "$YES" -eq 1 ]; then
    echo "错误: 未指定 --server，且尚无既有配置"
    exit 1
  fi
  printf '服务器 SSH 地址（如 ubuntu@***.***.***.***）: '
  read -r SERVER
fi
if [ -z "$SERVER" ]; then echo "错误: 服务器地址不能为空"; exit 1; fi

if [ -z "$SSH_PORT" ]; then SSH_PORT="${EXISTING_PORT:-22}"; fi
INTERVAL="${EXISTING_INTERVAL:-10}"
BATCH="${EXISTING_BATCH:-200}"

printf '{"server": "%s", "ssh_port": %s, "flush_interval_sec": %s, "batch_max": %s}\n' \
  "$SERVER" "$SSH_PORT" "$INTERVAL" "$BATCH" > "$DEST/config.json"
echo "已写入配置: server=$SERVER ssh_port=$SSH_PORT"

# 3. 免密连通检查
ssh_ok() {
  ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new \
    -p "$SSH_PORT" "$SERVER" 'true' >/dev/null 2>&1
}

LOCAL_MODE=0
if [ "$SERVER" = "local" ]; then LOCAL_MODE=1; fi

if [ "$LOCAL_MODE" -eq 1 ]; then
  echo "本地模式 (server=local): 命令直接发往本机 127.0.0.1:8090，不需要 ssh（适用于服务器本机）"
elif ! command -v ssh >/dev/null 2>&1; then
  echo "警告: 本机没有 ssh 命令，请先安装 OpenSSH 客户端（如 sudo apt install openssh-client）"
elif ssh_ok; then
  echo "免密登录 OK: ssh -p $SSH_PORT $SERVER"
else
  echo
  echo "免密登录尚未就绪: ssh -o BatchMode=yes -p $SSH_PORT $SERVER 失败"
  echo "请按下面步骤配置（只需一次）:"
  echo "  1) 没有密钥的话先生成:   ssh-keygen -t ed25519"
  echo "  2) 把公钥放到服务器:     ssh-copy-id -p $SSH_PORT $SERVER"
  echo "     （没有 ssh-copy-id 时: cat ~/.ssh/id_ed25519.pub | ssh -p $SSH_PORT $SERVER 'mkdir -p ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys'）"
  echo "  3) 自检:                 ssh -o BatchMode=yes -p $SSH_PORT $SERVER true"
  if [ "$YES" -eq 0 ]; then
    while :; do
      printf '重试(r) / 跳过继续(s) / 退出(q) [r]: '
      if ! read -r ans; then ans=s; fi
      case "${ans:-r}" in
        r|R)
          if ssh_ok; then echo "免密登录 OK"; break; fi
          echo "仍然失败 — 请检查上面的步骤（可用 ssh -v -p $SSH_PORT $SERVER true 排查）"
          ;;
        s|S) echo "跳过连通检查，继续安装（之后可运行 cmdlog flush 测试）"; break ;;
        q|Q) echo "已退出"; exit 1 ;;
        *) echo "请输入 r / s / q" ;;
      esac
    done
  else
    echo "（--yes 模式：告警并继续安装）"
  fi
fi

# 4. 服务端健康检查（不致命）
if [ "$LOCAL_MODE" -eq 1 ]; then
  health="$(curl -sS -m 5 http://127.0.0.1:8090/api/v1/health 2>/dev/null || true)"
  case "$health" in
    *'"ok":true'*|*'"ok": true'*) echo "服务端在线: $health" ;;
    *) echo "警告: 服务端未响应（本机 127.0.0.1:8090 无响应）— 请确认 cmdlog 服务已部署并启动" ;;
  esac
elif command -v ssh >/dev/null 2>&1 && ssh_ok; then
  health="$(ssh -o BatchMode=yes -o ConnectTimeout=5 -p "$SSH_PORT" "$SERVER" \
    'curl -sS -m 5 http://127.0.0.1:8090/api/v1/health' 2>/dev/null)"
  case "$health" in
    *'"ok":true'*|*'"ok": true'*) echo "服务端在线: $health" ;;
    *) echo "警告: 服务端未响应（ssh 已通，但 127.0.0.1:8090 无响应）— 请确认服务器上 cmdlog 服务已部署并启动" ;;
  esac
fi

# 5. 安装 shell 钩子（幂等 + 备份）
if [ -z "$SHELL_NAME" ]; then
  case "$(basename "${SHELL:-bash}")" in
    zsh) SHELL_NAME=zsh ;;
    *) SHELL_NAME=bash ;;
  esac
fi
if [ "$SHELL_NAME" != "bash" ] && [ "$SHELL_NAME" != "zsh" ]; then
  echo "错误: 不支持的 shell: ${SHELL_NAME}（支持 bash / zsh）"
  exit 1
fi
if [ -z "$RC_FILE" ]; then
  if [ "$SHELL_NAME" = "zsh" ]; then RC_FILE="$HOME/.zshrc"; else RC_FILE="$HOME/.bashrc"; fi
fi

if [ -f "$RC_FILE" ] && grep -qF "$MARK" "$RC_FILE"; then
  echo "rc 文件已包含 cmdlog hook，跳过写入: $RC_FILE"
else
  if [ -f "$RC_FILE" ]; then
    cp "$RC_FILE" "$RC_FILE.bak.$(date +%Y%m%d%H%M%S)"
    echo "已备份: $RC_FILE.bak.$(date +%Y%m%d%H%M%S)"
  fi
  printf '\n%s\n[ -f "$HOME/.cmdlog/hook.%s" ] && . "$HOME/.cmdlog/hook.%s"\n' \
    "$MARK" "$SHELL_NAME" "$SHELL_NAME" >> "$RC_FILE"
  echo "已向 ${RC_FILE} 追加 cmdlog hook（${SHELL_NAME}）"
fi

# 6. 完成摘要
if [ "$LOCAL_MODE" -eq 1 ]; then
  WEB_HINT="在你自己电脑上执行: ssh -N -L 8090:127.0.0.1:8090 <user@服务器IP>，然后浏览器访问 http://127.0.0.1:8090"
else
  WEB_HINT="ssh -N -L 8090:127.0.0.1:8090 -p $SSH_PORT $SERVER  然后浏览器访问 http://127.0.0.1:8090"
fi
cat <<EOF

== 安装完成 ==
  · 开一个新终端即可生效；当前终端可先执行:  source "$RC_FILE"
  · 查看状态: cmdlog status     立即上报: cmdlog flush
  · 暂停/恢复记录: cmdlog off / cmdlog on      下一条不记录: cmdlog skip
  · 打开网页:   $WEB_HINT
EOF
