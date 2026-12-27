# cmdlog

在终端里敲过的命令，自动汇总到你自己的 Linux 服务器上，随时网页搜索、存为常用命令、积累自己的 SSH 地址簿。

- 客户端：**纯 shell 钩子**（bash / zsh / Windows PowerShell），无需常驻进程、无需 sudo、无第三方依赖
- 服务端：**Python**（FastAPI + uvicorn + SQLite/FTS5），只监听 `127.0.0.1:8090`，通过 SSH 隧道访问网页
- 数据：**只存在你自己的服务器上**，前端/客户端不做任何第三方上报
- 脱敏：**先打码、后落盘**，密码/token/私钥等内容在离开你的机器之前就被替换或丢弃
- 开源协议：MIT

> 详细设计见 [docs/product-design.md](docs/product-design.md)。

---

## 1. 它是怎么工作的

```
┌───────────────────────┐   ┌───────────────────────┐   ┌───────────────────────┐
│ Windows PowerShell    │   │ Git Bash / WSL bash   │   │ Mac 终端 (zsh/bash)   │
│  prompt 包装捕获命令   │   │  PROMPT_COMMAND 捕获   │   │  zshaddhistory 捕获   │
└──────────┬────────────┘   └──────────┬────────────┘   └──────────┬────────────┘
           │  脱敏 → 追加到本地队列 ~/.cmdlog/queue.jsonl            │
           └───────────────────────┬───────────────────────────────┘
                                   │ 后台异步 flush（默认 ≥10s 一次，每批 ≤200 条）
                                   │ ssh -o BatchMode=yes 你的服务器 'curl ... /api/v1/ingest'
                                   ▼
                 ┌─────────────────────────────────────────┐
                 │ 你的 Linux 服务器                        │
                 │  uvicorn 127.0.0.1:8090 (systemd)       │
                 │  SQLite + FTS5  ~/cmdlog/data/cmdlog.db │
                 └───────────────────┬─────────────────────┘
                                     │ SSH 隧道（本地转发，不开任何公网端口）
                                     ▼
                     浏览器 http://127.0.0.1:8090
                     ├─ /            搜索 / 标签 / 笔记 / ☆存为常用命令
                     ├─ /favorites   常用命令（别名 + 备注 + 一键复制）
                     └─ /hosts       地址簿（从 ssh/scp/rsync 命令自动提取）
```

要点：

- **记录不阻塞终端**：捕获和入队只是本地写文件；上报在后台子进程里做，SSH 不通时保留队列、退避重试（连续失败 3 次后间隔放宽到 60 秒），恢复后自动补传。
- **至少一次投递 + 服务端去重**：每条记录带 `client_msg_id`（UUID），重复发送不会被重复入库。
- **服务端只监听 127.0.0.1**：网页默认靠 SSH 隧道访问，不需要开放新端口，也不用配 HTTPS 证书；需要手机/公网访问时可按 2.5 节加 nginx 443 反代。
- **登录 + 邀请码注册**：除健康检查和本机 ingest 外，所有网页/API 都要求登录（HttpOnly cookie 会话）；新账号必须凭已注册账号生成的邀请码注册，每个邀请码只能用一次。
- **服务端再做一遍脱敏兜底**（纵深防御，主防线在客户端）。

---

## 2. 快速开始

前提：一台 Linux 服务器（python3 ≥ 3.10，有 systemd 和 sudo），能 SSH 登录；本地机器有 `ssh` 和 `curl`。

### 2.1 服务器端部署（一次性）

```bash
# 把仓库放到服务器上（git clone 或 scp/tar 均可）
ssh user@your-server
git clone <your-repo-url> ~/cmdlog && cd ~/cmdlog
bash server/deploy/install-server.sh
```

`install-server.sh` 做的事（幂等，可重复执行，升级时也是重跑它）：

1. 在 `~/cmdlog/.venv` 创建 venv 并 `pip install -r server/requirements.txt`（fastapi、uvicorn；不装系统包）
2. 创建数据目录 `~/cmdlog/data`（700）
3. 生成并安装 `/etc/systemd/system/cmdlog-server.service`（`Restart=always`，仅绑定 `127.0.0.1:8090`）
4. `systemctl enable` + `restart`，轮询健康检查直到 `/api/v1/health` 返回 `ok:true`
5. 收紧数据库文件权限为 600

验证：

```bash
curl -sS http://127.0.0.1:8090/api/v1/health
# {"ok":true,"version":"0.1.0","fts":true,"commands":0,"hosts":0}
```

> 数据目录默认是 `<仓库目录>/data`，可用环境变量 `CMDLOG_DATA_DIR` 覆盖。

首次使用先生成一个账号（用户名 + 自动生成的随机密码）：

```bash
cd ~/cmdlog/server
CMDLOG_DATA_DIR=~/cmdlog/data ~/cmdlog/.venv/bin/python -m app.manage create-user admin
# username=admin
# password=<16 位随机密码>
```

把账号密码记在自己的电脑上（不要提交到仓库）。`app.manage` 还支持 `reset-password <user>`、`create-invite <user>`、`list-users`。

### 2.2 配置 SSH 免密登录（每台客户端机器一次性）

```bash
ssh-keygen -t ed25519            # 如果还没有密钥
ssh-copy-id user@your-server     # 把公钥拷到服务器
ssh -o BatchMode=yes user@your-server true   # 应无输出且成功
```

> 没有 `ssh-copy-id`（如 Windows）时：
> `cat ~/.ssh/id_ed25519.pub | ssh user@your-server 'mkdir -p ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys'`
> Windows 上也可以直接复用 Git 自带的 `ssh-copy-id`（在 Git Bash 里执行）。

### 2.3 客户端安装（每台机器，一条命令）

**macOS / Linux（bash 或 zsh）**：

```bash
cd cmdlog/client
./install.sh --server user@your-server
```

**Windows PowerShell（5.1 或 7+）**：

```powershell
cd cmdlog\client
.\install.ps1 -Server user@your-server
```

**Windows Git Bash 想同时记录 Git Bash 里的命令**：在 Git Bash 里再跑一次 `./install.sh --server user@your-server`。

**服务器本机（记录服务器自己 bash 里敲的命令）**：服务器无法 ssh 到自己，用本机直发模式：

```bash
cd ~/cmdlog/client && ./install.sh --server local
```

安装脚本会：

1. 拷脚本到 `~/.cmdlog/`，写入 `config.json`（已有配置的端口等参数会保留）
2. 检查免密 SSH 连通性（不通就打印 `ssh-keygen` / `ssh-copy-id` 步骤并让你重试；`--yes` 时仅告警继续）以及服务端健康检查
3. 把一行 `# cmdlog hook` + source 语句追加到 rc 文件（bash → `~/.bashrc`，zsh → `~/.zshrc`，PowerShell → `$PROFILE`），**改之前自动备份**；已有标记则跳过（幂等）

装完开一个新终端即可生效（当前终端先 `source ~/.bashrc` / 重启 PowerShell 窗口）。

常用参数：

| 参数（install.sh） | 参数（install.ps1） | 说明 |
|---|---|---|
| `--server USER@HOST` | `-Server USER@HOST` | 服务器 SSH 地址；已安装过可省略（沿用旧配置）；`local` = 本机直发 |
| `--ssh-port PORT` | `-SshPort PORT` | SSH 端口，默认 22 |
| `--shell bash\|zsh` | — | 安装哪种 shell 钩子，默认按 `$SHELL` 判断 |
| `--rc-file PATH` | `-ProfilePath PATH` | 指定 rc / profile 文件 |
| `--yes` | `-Yes` | 无人值守，不提问 |

> Windows 若提示脚本被禁止运行（ExecutionPolicy 为 Restricted）：`Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`，然后重跑。安装器不会替你改执行策略。

### 2.4 打开网页

在**你自己的电脑**上建一条 SSH 隧道（保持这个窗口开着）：

```bash
ssh -N -L 8090:127.0.0.1:8090 user@your-server
```

然后浏览器访问 <http://127.0.0.1:8090>（未登录会跳到 `/login`，用上面 `create-user` 生成的账号登录）：

- `/login`、`/register` 登录 / 注册：注册必须填写邀请码（由已注册账号在「账号」页生成，一次性使用）
- `/` 搜索页：关键词 + 主机/标签/平台/时间筛选；结果是终端风格的紧凑表格（时间、主机、平台、退出码、命令一行显示、☆）；点任意行在**右侧抽屉**查看完整命令、元信息，写笔记、加标签、存为**常用命令**（别名/备注默认空，可随时填）
- `/favorites` 常用命令：收藏时别名、备注默认空；之后可随时编辑，点一下复制命令；支持关键词过滤；同样点行在右侧抽屉编辑别名/备注
- `/hosts` 地址簿：从 `ssh/scp/sftp/rsync/ssh-copy-id` 命令里自动提取 `user@address` 和 `-p 端口`，记录命中次数与最近使用时间，可写备注；点行在右侧抽屉查看/编辑，一键复制 `ssh` 命令
- `/account` 账号页：查看当前账号、退出登录、生成邀请码并查看各邀请码的使用状态（右上角显示当前用户名和「退出」）

键盘操作（不用鼠标）：`/` 聚焦搜索框；`↑` / `↓` 选行（搜索框里按 `↓` 直接进入列表）；`Enter` 复制选中行的命令；`f` 收藏/取消收藏（搜索页）；`Esc` 退出输入框或关闭右侧抽屉。

### 2.5 公网 HTTPS 访问（可选，没有域名时用 IP 证书）

默认只监听 `127.0.0.1:8090`；如果要从手机/外网直接访问，用 nginx 443 反代 + Let's Encrypt 的 IP 证书（有效期约 6 天，需自动续期）：

1. **放行验证目录**：在 80 端口的 server 块里加例外（`^~` 优先于其它正则 location），让 ACME 的 HTTP-01 校验文件可被公网读到：

   ```nginx
   location ^~ /.well-known/acme-challenge/ {
       root /var/www/certbot;
       auth_basic off;
       default_type text/plain;
   }
   ```

   然后 `sudo mkdir -p /var/www/certbot && sudo chown $USER /var/www/certbot && sudo nginx -t && sudo systemctl reload nginx`。

2. **用户态安装 certbot（≥ 5.4 才支持 webroot + IP 标识）并申请证书**：

   ```bash
   python3 -m venv ~/certbot-venv && ~/certbot-venv/bin/pip install certbot
   mkdir -p ~/certbot
   ~/certbot-venv/bin/certbot certonly \
     --config-dir ~/certbot/config --work-dir ~/certbot/work --logs-dir ~/certbot/logs \
     --non-interactive --agree-tos --register-unsafely-without-email \
     --webroot -w /var/www/certbot \
     --ip-address YOUR_SERVER_IP --required-profile shortlived \
     --deploy-hook "sudo -n systemctl reload nginx"
   ```

   IP 证书只能用 `shortlived` profile，且只支持 HTTP-01 / TLS-ALPN-01（不能 DNS-01）。证书在 `~/certbot/config/live/YOUR_SERVER_IP/`。

3. **加 443 反代**（`/etc/nginx/conf.d/cmdlog.conf`，不碰 80 端口原有站点）：

   ```nginx
   limit_req_zone $binary_remote_addr zone=cmdlog_auth:10m rate=30r/m;

   server {
       listen 443 ssl;
       http2 on;
       server_name YOUR_SERVER_IP;

       ssl_certificate     /home/USER/certbot/config/live/YOUR_SERVER_IP/fullchain.pem;
       ssl_certificate_key /home/USER/certbot/config/live/YOUR_SERVER_IP/privkey.pem;
       ssl_protocols TLSv1.2 TLSv1.3;
       add_header Strict-Transport-Security "max-age=31536000" always;

       location = /api/v1/ingest { return 403; }   # 公网禁止写入，记录只能走 SSH 隧道

       location = /api/v1/auth/login {
           limit_req zone=cmdlog_auth burst=10 nodelay;
           limit_req_status 429;
           proxy_pass http://127.0.0.1:8090;
           proxy_set_header Host $host;
           proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
           proxy_set_header X-Forwarded-Proto $scheme;
       }
       # /api/v1/auth/register 同样加限流；其余统一：

       location / {
           proxy_pass http://127.0.0.1:8090;
           proxy_set_header Host $host;
           proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
           proxy_set_header X-Forwarded-Proto $scheme;
       }
   }
   ```

   应用根据 `X-Forwarded-Proto: https` 给会话 cookie 加 `Secure`。`sudo nginx -t && sudo systemctl reload nginx`，并在云厂商安全组放行入站 TCP 443。

4. **自动续期**：6 天证书必须自动续。加一条 cron（每 6 小时跑一次，certbot 会按 ARI 窗口续期并触发 `renew_hook` 重载 nginx）：

   ```cron
   17 */6 * * * /home/USER/certbot-venv/bin/certbot renew --quiet --config-dir /home/USER/certbot/config --work-dir /home/USER/certbot/work --logs-dir /home/USER/certbot/logs >> /home/USER/certbot/renew.log 2>&1
   ```

   可用 `certbot renew --dry-run --config-dir ... --work-dir ... --logs-dir ...` 演练。

---

## 3. 日常使用

在任意新开的交互式终端里：

| 命令 | 作用 |
|---|---|
| `cmdlog status`（或 `cmdlog st`） | 查看配置目录、服务器、记录状态、队列积压、上次上报时间、连续失败数 |
| `cmdlog flush` | 立即上报一次（排查连通性时用） |
| `cmdlog skip` | 下一条命令不记录（例如要输入明文密码的临时操作） |
| `cmdlog off` | 暂停记录（一直生效直到 `cmdlog on`） |
| `cmdlog on` | 恢复记录 |

PowerShell 里同样有 `cmdlog status / flush / skip / on / off`。

---

## 4. 配置与文件

`~/.cmdlog/` 目录：

```
~/.cmdlog/
├── config.json      # 配置
├── queue.jsonl      # 待上报队列（JSON Lines，一行一条）
├── state.json       # {"last_attempt": <unix 秒>, "fails": <连续失败次数>}
├── redact.extra     # 可选：自定义脱敏正则（每行一条 ERE，`#` 开头为注释）
├── disabled         # 存在即暂停记录（cmdlog off 创建）
├── skip_next        # 存在则下一条不记录（cmdlog skip 创建）
├── warn.log         # 队列溢出裁剪、持续失败等告警
├── cmdlog.sh / hook.bash / hook.zsh        # bash / zsh
└── cmdlog.ps1 / hook.ps1                   # PowerShell
```

`config.json`：

```json
{
  "server": "user@your-server",
  "ssh_port": 22,
  "flush_interval_sec": 10,
  "batch_max": 200
}
```

| 字段 | 说明 |
|---|---|
| `server` | `USER@HOST`；写 `"local"` 表示本机直发 `http://127.0.0.1:8090`（服务器本机用，不需要 ssh） |
| `ssh_port` | SSH 端口，默认 22 |
| `flush_interval_sec` | 两次自动上报的最小间隔（秒），默认 10；连续失败 ≥3 次时自动放宽到至少 60 |
| `batch_max` | 每次最多上报多少条，默认 200（超出的留在队列里，下次继续） |

记录字段（一条 JSONL）：`client_msg_id`、`ts_utc`（UTC，ISO8601，秒级）、`host`、`uname`（用户名）、`cwd`、`shell`、`platform`（linux/darwin/windows/other）、`command`、`exit_code`（未知时为 `null`）。

队列保护：超过 5000 行或 10 MB 时裁剪为保留最近 4000 行并写 `warn.log`；单条命令超过 8192 字符截断并追加 `…[truncated]`。

---

## 5. 脱敏规则

**原则：先打码、后落盘**——命中部分替换为 `«redacted»`（U+00AB … U+00BB），保留命令的学习结构；私钥头整条丢弃。bash / zsh / PowerShell 三端以及服务端兜底使用同一套规则：

| 规则 | 示例 → 结果 |
|---|---|
| 关键词 `keyword=值` 或 `keyword: 值`（不区分大小写；keyword ∈ password, passwd, pwd, secret, token, api_key / apikey / api-key, credential, authorization；允许前后缀如 `DB_PASSWORD`、`x-api-key`） | `mysql -u root password=hunter2` → `mysql -u root password=«redacted»` |
| 带 scheme 的值（bearer / basic / token / digest / negotiate） | `curl -H "Authorization: Bearer xyz"` → `curl -H "Authorization:«redacted»"` |
| 值可以是 `"双引号"`、`'单引号'` 或裸值；引号内的整体打码，行内其它字符（含尾引号）保留 | `export PASSWORD="my pass"` → `export PASSWORD=«redacted»` |
| `--flag` 形式 | `myapp --token=abc123 --run` → `myapp --token=«redacted» --run` |
| `sshpass -p 密码` | `sshpass -p secret ssh ...` → `sshpass -p «redacted» ssh ...` |
| 云/平台 token 前缀 | `AKIA…`（AWS）、`ghp_…`（GitHub）、`sk-…`（OpenAI 类）、`xox[baprs]-…`（Slack） |
| `-----BEGIN … PRIVATE KEY-----` | **整条命令丢弃，不入队** |

补充：

- `~/.cmdlog/redact.extra`：每行一条扩展正则（POSIX ERE；PowerShell 用 .NET 正则，等价写法基本通用），命中即替换为 `«redacted»`。
- 过宽的规则（如把任意 `-p xxx` 打码）默认不内置，避免误伤 `ssh -p 22`；需要时加进 `redact.extra`。
- 极端敏感的操作可以直接 `cmdlog skip` 再敲下一条。
- 服务端 ingest 会用同样的规则再过滤一遍（纵深防御）。

---

## 6. Linux 服务器运维

```bash
sudo systemctl status cmdlog-server          # 状态
sudo systemctl restart cmdlog-server         # 重启
sudo journalctl -u cmdlog-server -n 50       # 日志
```

- 升级：`cd ~/cmdlog && git pull && bash server/deploy/install-server.sh`
- 清空全部记录：`sudo systemctl stop cmdlog-server && rm -f ~/cmdlog/data/cmdlog.db* && sudo systemctl start cmdlog-server`（启动时自动重建表结构；注意账号和邀请码在同一个库里，清库后需重新 `create-user`）
- 数据只有 `~/cmdlog/data/cmdlog.db`（及 WAL 期间的同名 `-wal/-shm`）和 `auth_secret`（会话签名密钥，权限 600；丢失只会让所有人重新登录）；直接备份/拷走即可
- 忘记密码：`cd ~/cmdlog/server && CMDLOG_DATA_DIR=~/cmdlog/data ~/cmdlog/.venv/bin/python -m app.manage reset-password <user>`（不带 `--password` 会生成新随机密码）

### API 一览（全部在 127.0.0.1:8090 上，经隧道或本机访问）

除 `/api/v1/health`、`/api/v1/ingest` 和登录/注册接口外，其余 API 都要求登录（`cmdlog_session` cookie；未登录返回 401，页面返回 302 到 `/login`）。`/api/v1/ingest` 只应通过 SSH 隧道在本机调用，公网反代时需在 nginx 拦截。

| 方法 | 路径 | 作用 |
|---|---|---|
| POST | `/api/v1/ingest` | 批量接收 JSONL：去重 + 脱敏兜底 + 地址簿提取，返回 `{accepted, duplicates, skipped}` |
| POST | `/api/v1/auth/login` | 用户名 + 密码登录，成功后下发 HttpOnly 会话 cookie（30 天） |
| POST | `/api/v1/auth/register` | 注册：`{username, password, invite_code}`，邀请码必须有效且未使用；成功后自动登录 |
| POST | `/api/v1/auth/logout` | 退出登录（清除 cookie） |
| GET | `/api/v1/auth/me` | 当前登录用户信息 |
| GET / POST | `/api/v1/invites` | 查看自己生成的邀请码（含使用状态）/ 生成新邀请码 |
| GET | `/api/v1/search` | 全文搜索（FTS5，支持前缀）：`q`、`host`、`tag`、`platform`、`shell`、`since`、`until`、`limit`、`offset` |
| GET | `/api/v1/commands/{id}` | 单条命令详情（含标签、笔记） |
| POST / DELETE | `/api/v1/commands/{id}/tags`、`/tags/{tag}` | 加 / 删标签 |
| PUT / DELETE | `/api/v1/commands/{id}/note` | 写 / 清笔记 |
| POST | `/api/v1/commands/{id}/favorite` | 存为常用命令（可带 `alias`、`note`，默认空） |
| DELETE | `/api/v1/commands/{id}/favorite` | 取消收藏 |
| GET | `/api/v1/favorites` | 常用命令列表（`?q=` 过滤） |
| PUT | `/api/v1/favorites/{fav_id}` | 改收藏的别名 / 备注 |
| GET | `/api/v1/hosts` | 地址簿列表 |
| PUT | `/api/v1/hosts/{host_id}/note` | 地址簿备注 |
| GET | `/api/v1/stats` | 今日 / 本周 / 累计数量、按主机分布、近 30 天按天计数 |
| GET | `/api/v1/health` | 健康检查 |

---

## 7. 测试

```bash
# 服务端（pytest，42 个用例）
cd cmdlog
python -m venv .venv
.venv/bin/pip install -r server/requirements-dev.txt
.venv/bin/python -m pytest server/tests -q

# 客户端：bash / zsh 核心 + 钩子（在 Git Bash / Linux / macOS 下）
bash client/tests/run-tests.sh

# 客户端：PowerShell（用一个临时 USERPROFILE，不碰你真实的 ~/.cmdlog）
# 注意：同时把 PSModuleAnalysisCachePath 指到临时目录——否则 PS 5.1 在 USERPROFILE 被改写时
# 可能把模块缓存写到当前目录的 .\Microsoft\ 下。
# Git Bash 里：
T=$(mktemp -d) && WT="$(cygpath -w "$T")"
USERPROFILE="$WT" PSModuleAnalysisCachePath="$WT\\mac.bin" powershell.exe -NoProfile -ExecutionPolicy Bypass -File client/tests/run-tests.ps1
# PowerShell 里（在仓库根目录下）：
$t = Join-Path $env:TEMP "cmdlog-test"; New-Item -ItemType Directory -Force $t | Out-Null
$env:PSModuleAnalysisCachePath = Join-Path $t "mac.bin"
$env:USERPROFILE = $t; powershell -NoProfile -ExecutionPolicy Bypass -File client\tests\run-tests.ps1
```

覆盖内容：脱敏规则（含精确输出断言）、入队 JSON 合法性、skip/off/on、队列裁剪、flush（成功 / 批量上限 / 失败保留 / 恢复 / `local` 直发）、幂等钩子、真实交互式会话捕获（bash 与 PowerShell 隐藏控制台会话）。

---

## 8. 已知局限（如实写明）

1. **多行命令记录不完整**：heredoc、反斜杠续行、`for/if` 块等，bash 取的是 history 里的一条（可能拼成一行或多条），zsh / PowerShell 尽力而为；学习用途足够，但不是审计级。
2. **只记录交互式终端**：脚本文件、`ssh server 'cmd'` 远程一次性命令、非交互 shell、cron 等不会记录。
3. **zsh 未在真实 macOS 上端到端验证**（开发环境是 Windows + Linux；zsh 实现按官方 hook 机制编写并人工审阅）。如遇问题欢迎提 issue。
4. **PowerShell 退出码**：命令是 cmdlet 且失败时，`$LASTEXITCODE` 可能仍是上一条原生程序的值；此时按 `$?` 记为 1。退出码仅供参考。
5. **队列裁剪 / flush 竞态**：退出极端并发下，本地队列在「flush 后回写」与「同瞬间新入队」之间有一处毫秒级窗口，极小概率丢失刚敲的那一条（多设备/多窗口同时 flush 不会发生，因为同一台机器有 `.flush.lock`）。
6. **`kill -9` 结束终端**：最后一条尚未 flush 的记录在磁盘队列里不会丢，但可能延迟到下次启动终端才补传。
7. **每次 flush 有一次 SSH 握手**（约 0.5–1 秒），但在后台执行，不影响输入；`server: "local"` 模式无此开销。
8. **公网访问需要自行配置**：默认只监听 `127.0.0.1:8090`，靠 SSH 隧道访问；公网 HTTPS 需按 2.5 节自己配 nginx 443 + Let's Encrypt IP 证书（无域名也能用，但证书只有约 6 天有效期，靠 certbot 自动续期）。注册必须邀请码、没有邮件找回密码（用 `app.manage reset-password`）。
9. **无删除命令 API**：搜索/收藏/地址簿都有，但单条命令删除接口未做（清空请用第 6 节的清库方法）。
10. **中文 Windows 的 Git Bash**：`hostname` 等系统命令返回 GBK 字节时，客户端会转 UTF-8 或降级为 ASCII；中文主机名（如「我的电脑」）已验证能正确入库。
11. **安装脚本修改的 rc 文件**：只追加一行 `# cmdlog hook` 标记块；卸载时删掉该行并删除 `~/.cmdlog/` 即可（或还原自动备份 `*.bak.YYYYMMDDHHMMSS`）。

---

## 9. 卸载

```bash
# 客户端（各机器）
rm -rf ~/.cmdlog
# 然后从 ~/.bashrc / ~/.zshrc / $PROFILE 里删掉 `# cmdlog hook` 及下一行（或还原 .bak 备份）

# 服务器
sudo systemctl disable --now cmdlog-server
sudo rm /etc/systemd/system/cmdlog-server.service
sudo systemctl daemon-reload
rm -rf ~/cmdlog
# 服务器 ~/.bashrc 里同样删掉 `# cmdlog hook` 两行（或还原 /home/ubuntu/.bashrc.bak.*）
```

---

## 10. English overview

**cmdlog** records the commands you type in Windows PowerShell, Git Bash / Linux bash, and macOS zsh/bash, ships them (redacted, asynchronously, over passwordless SSH) to your own Linux server, and gives you a web UI to search them, save favorites, and build an SSH address book. By default no ports are opened: the server listens on `127.0.0.1:8090` only and the UI is reached through an SSH tunnel (an optional nginx 443 + Let's Encrypt IP-certificate setup is described in section 2.5). The UI/API require a logged-in session (cookie); the first account is created on the server with `python -m app.manage create-user <name>`, and every additional account must register with a single-use invite code generated from an existing account's Account page.

Quick start:

1. **Server** (once): `git clone <repo> ~/cmdlog && bash ~/cmdlog/server/deploy/install-server.sh` (creates venv, installs a systemd unit `cmdlog-server`, enables and starts it, health-checks it).
2. **Passwordless SSH** from each client machine: `ssh-copy-id user@your-server`.
3. **Client** (each machine): `./client/install.sh --server user@your-server` (bash/zsh, incl. Git Bash), or `.\client\install.ps1 -Server user@your-server` (PowerShell). On the server host itself use `--server local` (direct `curl` to 127.0.0.1:8090).
4. **Web UI**: `ssh -N -L 8090:127.0.0.1:8090 user@your-server`, then open <http://127.0.0.1:8090>. The search page is a dense terminal-style table; click a row to open a right-hand drawer with the full command, tags, note and favorite controls. Keyboard: `/` focus search, `↑`/`↓` select, `Enter` copy, `f` favorite, `Esc` close.

Highlights: hooks are pure shell/PowerShell (no daemon, no root), local JSONL queue with at-least-once delivery and server-side UUID dedup, client-side redaction before anything touches disk (`«redacted»`, private keys dropped entirely, extendable via `~/.cmdlog/redact.extra`), SQLite + FTS5 search, favorites with optional alias/note, automatic SSH host extraction, `cmdlog status|flush|skip|on|off`.

Known limitations are listed in section 8 above. Licensed under the [MIT License](LICENSE).
