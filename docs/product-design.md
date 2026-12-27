# cmdlog 产品设计文档（v1）

> 状态：待你审阅确认 ｜ 日期：2026-12-26
> 工作名 `cmdlog`，可随时改名。交付位置：`D:\ai\qoder_project\ai_tool\cmdlog\`
> 你确认没问题后，我按本文档在你睡觉期间施工。

## 0. TL;DR（30 秒版）

- **做什么**：自动记录你在 4 类机器终端里敲过的命令（Windows PowerShell、远程 Linux 服务器、Mac、你的 Ubuntu 服务器），统一存到你 Ubuntu 服务器（***.***.***.***）的 SQLite；网页搜索、加标签/笔记、点击历史一键存为「常用命令」、自动聚合 SSH 服务器地址簿。
- **怎么做**：客户端只是几十行 shell 钩子脚本（零依赖、无常驻进程），命令执行后自动追加到本地队列，再经 **SSH 免密通道**批量转发到服务器；服务端是一个 **Python FastAPI** 服务，只监听 127.0.0.1:8090，内置网页搜索界面。
- **安装体验**：一键脚本 `install.sh` / `install.ps1`，自动改 shell 配置（带备份、幂等），向导引导填服务器地址并验证免密连通——用户永远不用手动编辑配置文件。
- **开源与隐私**：整个仓库开源（MIT License）；你的命令数据只存在你自己服务器的 SQLite 里，网页仅经 SSH 隧道访问，不对公网暴露。

## 1. 目标与非目标

### 1.1 目标（v1 必须做到）

| # | 目标 |
|---|---|
| G1 | 采集 Windows PowerShell（5.1 与 7+）、Linux bash、Linux/Mac zsh 上输入的命令 |
| G2 | 命令自动上报到你的 Ubuntu 服务器；断网不丢数据（本地队列 + 自动重试补传） |
| G3 | SQLite 存储，字段含：命令、时间、主机名、用户、当时目录、shell 类型、平台、退出码 |
| G4 | 网页搜索：全文检索，按主机/标签/平台/时间筛选 |
| G5 | 给命令加标签、写笔记（学习积累场景） |
| G6 | 地址簿：自动识别 ssh/scp/rsync 里的 user@host 并聚合，可加备注 |
| G7 | 敏感信息脱敏：客户端本地把密码/token 类内容打码，**绝不出机器** |
| G8 | 一键安装：脚本自动完成配置修改 + 免密验证 + 连通测试 |
| G9 | 开源就绪：完整仓库结构、README（中英）、MIT License、规范 git 提交历史 |
| G10 | 常用命令：网页上点击任意历史记录即可收藏，可加别名和备注（都默认为空）；「常用命令」页集中展示、一键复制 |

### 1.2 非目标（v1 明确不做）

- HTTP 直传通道（只做 SSH 通道；HTTP transport 列入 v2）
- 多用户 / 权限体系（定位单人个人工具）
- Mac 真机测试（zsh 钩子与 Linux 同一套逻辑，装法相同，留给你日后自装）
- 命令补全/推荐、周报邮件、统计图表等高级功能
- 队列文件 E2E 加密（脱敏已在客户端完成；SSH 传输已加密；SQLite 落盘明文靠服务器文件权限 600 保护）
- Docker 打包（用 venv + systemd 更直观，也符合练手目的）

## 2. 总体架构

```
┌─ Windows (PowerShell 钩子) ──┐
├─ 远程 Linux (bash/zsh 钩子) ─┤  每台机器都有 ~/.cmdlog/：
├─ Mac (zsh 钩子) ─────────────┤  config.json + queue.jsonl + 钩子脚本
├─ Ubuntu 服务器 (bash 钩子) ──┘
│                               命令执行 → 敏感打码 → 追加本地队列（纯本地，零延迟）
│                               每 10 秒（至多）异步 flush：
│   ssh user@server "curl --data-binary @- http://127.0.0.1:8090/api/v1/ingest" < 队列
▼
SSH 22 端口（密钥认证，全程加密，不开任何新端口）
▼
┌─ 你的 Ubuntu 服务器 (***.***.***.***) ─────────────────────┐
│  cmdlog-server：FastAPI + uvicorn（systemd 服务，自愈）    │
│  只监听 127.0.0.1:8090，不对公网暴露                       │
│  SQLite：~/cmdlog/data/cmdlog.db（权限 600）              │
│  内置网页：搜索 / 命令详情+标签笔记 / 地址簿               │
│  ingest 时自动提取 ssh 地址 → hosts 表                    │
└──────────────────────────────────────────────────────────┘
▼
你查命令：ssh -L 8090:127.0.0.1:8090 ubuntu@***.***.***.***
浏览器打开 http://localhost:8090
```

数据流要点：

1. **写路径**：钩子 → queue.jsonl → ssh+curl → POST /api/v1/ingest → SQLite
2. **读路径**：浏览器 → SSH 隧道 → FastAPI 静态页/API → SQLite
3. **至少一次投递**：每条记录带 `client_msg_id`（UUID），服务端按它去重，断线重传不会产生重复数据

## 3. 技术选型（已与你确认）

| 层 | 选择 | 理由 |
|---|---|---|
| 客户端钩子 | 纯 shell 脚本（bash/zsh/PowerShell） | 零依赖、可审计、开源贡献友好 |
| 传输 | SSH 免密 + 远端 curl 打 localhost | 不开端口、不要证书、兼容跳板机；你免密已就绪 |
| 服务端框架 | Python 3.14 + FastAPI + uvicorn | 练手目标；自带 /docs 交互式 API 文档 |
| 存储 | SQLite（Python 标准库 sqlite3，不用 ORM） | 免装数据库；规避 3.14 上 ORM 兼容风险 |
| 全文搜索 | SQLite FTS5（启动时检测，不可用降级 LIKE） | 标准库自带，零额外依赖 |
| 网页 | 原生 HTML/CSS/JS，无构建工具 | 内嵌 FastAPI static 目录，零前端工程 |
| 进程管理 | systemd 系统级服务（服务器免密 sudo 已确认） | 开机自启 + 崩溃自动拉起 |
| 版本管理 | git 本地仓库 + 规范提交历史（练手）；等你建好 GitHub 仓库再 push | — |

## 4. 数据模型（SQLite）

```sql
commands (
  id            INTEGER PRIMARY KEY AUTOINCREMENT,
  client_msg_id TEXT UNIQUE NOT NULL,  -- 客户端 UUID，去重键
  ts_utc        TEXT NOT NULL,         -- ISO8601 UTC 时间
  host          TEXT NOT NULL,         -- 主机名
  uname         TEXT NOT NULL,         -- 该机器上的用户名
  cwd           TEXT,                  -- 当时工作目录
  shell         TEXT,                  -- bash / zsh / powershell / pwsh
  platform      TEXT,                  -- windows / linux / darwin
  command       TEXT NOT NULL,         -- 已脱敏命令（超 8KB 截断）
  exit_code     INTEGER                -- 尽力获取（bash $? / PS $?）
)
tags  (id, command_id FK, tag, created_at, UNIQUE(command_id, tag))
notes (command_id PK FK, text, updated_at)
favorites (                    -- 常用命令
  id, command_id FK UNIQUE,    -- 收藏的是哪条历史记录
  alias,                       -- 别名昵称，如「重启 nginx」，默认空
  note,                        -- 备注，默认空
  added_ts
)
hosts (                         -- 地址簿
  id, ssh_user, ssh_address, ssh_port,
  first_seen_ts, last_seen_ts, hit_count, note,
  UNIQUE(ssh_user, ssh_address, ssh_port)
)
```

时间说明：每条记录都带 `ts_utc`（UTC 存储、精确到秒；采集时机是命令执行完成后的下一个提示符，所以 ≈ 命令完成时刻）；网页显示时按浏览器本地时区转换；搜索支持时间范围筛选（since/until）。

地址簿提取规则（服务端 ingest 时执行）：

- `ssh [选项] user@host [-p 端口]`
- `scp [选项] ... user@host:路径`
- `rsync ... user@host:路径`
- 命中即 upsert 进 hosts 表，更新 last_seen_ts / hit_count

## 5. 客户端设计（每台机器）

### 5.1 目录结构 `~/.cmdlog/`

```
~/.cmdlog/
├── config.json      # 服务器地址、flush 参数、脱敏规则扩展
├── queue.jsonl      # 待上报队列（JSON Lines，一行一条记录）
├── state.json       # 上次 flush 时间、连续失败计数（退避用）
├── hook.bash        # bash 钩子        ├─ cmdlog.sh   # CLI（flush/status/skip/on/off）
├── hook.zsh         # zsh 钩子         ├─ cmdlog.ps1  # PowerShell 版 CLI
├── hook.ps1         # PowerShell 钩子  └─ warn.log    # 队列溢出、持续失败等告警
```

### 5.2 记录机制（三平台一致）

| 平台 | 钩子点 | 取"最近一条命令"的方式 |
|---|---|---|
| bash | PROMPT_COMMAND 包装 | `history 1` 取最近条目，与上次对比去重 |
| zsh | `zshaddhistory` 保存待记命令 + `precmd` 触发记录 | `__cmdlog_pending`（由 zshaddhistory 填充） |
| PowerShell | prompt 函数 | `Get-History -Count 1` 对比 Id 增量 |

每条命令的处理流程：

1. 取最近完成的命令 → 跳过空行与重复条目
2. 若存在 `cmdlog skip` 标志 → 丢弃本条并清除标志
3. **敏感打码**（见 5.4）→ 超 8KB 截断
4. 追加一行 JSON 到 queue.jsonl（含 client_msg_id、host、user、cwd、shell、platform、exit_code）
5. 判断 flush 条件：队列非空 且（距上次 ≥10 秒 或 积压 ≥200 条）→ **异步后台** flush，绝不阻塞提示符

### 5.3 flush（SSH 通道）

```bash
ssh -o BatchMode=yes -o ConnectTimeout=5 ubuntu@***.***.***.*** \
  "curl -sS -m 10 -X POST -H 'Content-Type: application/json' \
   --data-binary @- http://127.0.0.1:8090/api/v1/ingest" < batch.jsonl
```

- 每批最多 200 条；服务端返回 `{accepted, duplicates, skipped}`
- HTTP 200 → 从队列删除**实际已发送的那几行**（`tail -n +sent+1`，避免删掉 flush 期间新入队的记录）；失败 → 保留队列，下次触发重试；连续失败 3 次后重试间隔放宽到 60 秒（断网时不空耗）
- PowerShell 版用 `Start-Process ... -WindowStyle Hidden -File cmdlog.ps1 flush` 实现同样的异步效果
- 前提：服务器有 curl（已确认 /usr/bin/curl ✓）

**本机直发模式（`"server": "local"`）**：当安装目标就是服务器自己时（服务器无法 ssh 到自己，`Permission denied (publickey,password)`），
`config.json` 写 `"server": "local"`，flush 改为直接 `curl ... http://127.0.0.1:8090/api/v1/ingest`，不经过 ssh；
安装脚本会跳过 ssh 免密检查，改为直接检查本机 `127.0.0.1:8090/api/v1/health`。
安装命令：`./install.sh --server local`（Linux 服务器本机）或 `.\install.ps1 -Server local`（Windows 本机）。

### 5.4 敏感信息脱敏（客户端本地，最重要的安全设计）

**原则：先打码、后落盘，敏感内容永远不出你的机器。**

默认规则（正则命中部分替换为 `«redacted»`，保留命令的学习结构；bash/zsh/PowerShell 三端规则一致）：

```
<keyword>[=:] <scheme> <value>          keyword=password|passwd|pwd|secret|token|api[_-]?key|credential|authorization
                                        scheme=bearer|basic|token|digest|negotiate；如 Authorization: Bearer xxx
<keyword>[=:] <value>                   value 可为 "双引号" / '单引号' / 裸值（遇引号即止，尾引号保留）
--<keyword>[= ]<value>                  如 --token=abc、--password xxx
sshpass -p <value>
AKIA[0-9A-Z]{16}                        AWS Access Key
ghp_[A-Za-z0-9]{36}                     GitHub Token
sk-[A-Za-z0-9]{20,}                     OpenAI 类 Key
xox[baprs]-[A-Za-z0-9-]{10,}            Slack Token
-----BEGIN [A-Z ]*PRIVATE KEY-----      命中即整条丢弃（硬规则，整条不入队）
```

- `~/.cmdlog/redact.extra` 文件（每行一条 ERE 正则，`#` 开头为注释；命中替换为 `«redacted»`）可追加你自己的规则；bash 用 `sed -E`、PowerShell 用 .NET 正则（IgnoreCase）
- `cmdlog skip`：主动跳过下一条命令（极端敏感操作用）
- 服务端 ingest 时再做一层兜底过滤（纵深防御，非主防线）
- 说明：`-p xxx` 这类过宽模式默认**不**内置（会误伤 `ssh -p 22`），可在配置里自行加

### 5.5 队列保护

- 上限 5000 条 / 10MB，超限丢弃最旧条目并写 warn.log
- 单条命令超 8KB 截断（防止粘贴大文件撑爆队列）

### 5.6 CLI（`cmdlog` 命令）

| 命令 | 作用 |
|---|---|
| `cmdlog status` | 队列积压数、上次 flush 时间、服务器连通性 |
| `cmdlog flush` | 立即触发一次上报 |
| `cmdlog skip` | 下一条命令不记录 |
| `cmdlog on` / `cmdlog off` | 暂停 / 恢复记录 |

## 6. 服务端设计

### 6.1 API 清单

| 方法 | 路径 | 作用 |
|---|---|---|
| POST | /api/v1/ingest | 批量接收 JSONL：去重 + 脱敏兜底 + 地址簿提取 |
| GET | /api/v1/search | 全文搜索：q / host / tag / platform / shell / since / until / 分页 |
| GET | /api/v1/commands/{id} | 单条命令详情（含标签、笔记） |
| POST / DELETE | /api/v1/commands/{id}/tags | 加 / 删标签 |
| PUT / DELETE | /api/v1/commands/{id}/note | 写 / 清笔记 |
| POST / DELETE | /api/v1/commands/{id}/favorite | 存为 / 取消「常用命令」（POST 可带 alias 别名、note 备注，均默认为空） |
| PUT | /api/v1/favorites/{id} | 修改收藏的别名 / 备注 |
| GET | /api/v1/favorites | 常用命令列表（支持关键词过滤） |
| GET | /api/v1/hosts | 地址簿列表（含 hit_count、last_seen、备注） |
| PUT | /api/v1/hosts/{id}/note | 地址簿备注 |
| GET | /api/v1/stats | 简单统计：每日命令数、按主机分布 |
| GET | /api/v1/health | 健康检查（安装脚本与测试用） |

鉴权：登录 + 邀请码注册（已实现）。`POST /api/v1/auth/login` 校验 scrypt 密码哈希后下发 HMAC 签名的 HttpOnly 会话 cookie（30 天，经 HTTPS 时为 Secure）；`POST /api/v1/auth/register` 必须携带有效且未使用的邀请码（已注册用户在 `/account` 页生成，一次性）；`POST /api/v1/auth/logout`、`GET /api/v1/auth/me`、`GET|POST /api/v1/invites`。除 `/api/v1/health`、`/api/v1/ingest` 与登录/注册/退出外，所有页面与 API 都要求登录：未登录的 `/api/*` 返回 401，页面 302 到 `/login`。第一个账号在服务器用 `python -m app.manage create-user <name>` 生成。公网 HTTPS（可选）由 nginx 443 反代 + Let's Encrypt IP 短证书提供，nginx 屏蔽公网 `/api/v1/ingest` 并对登录/注册限流。

### 6.2 网页界面（内嵌 FastAPI，原生 HTML/JS）

- **整体风格**：终端风格的紧凑表格（无卡片边框），表头吸顶；多行命令在列表里单行显示并省略，换行以 ` ⏎ ` 表示，完整命令见右侧抽屉
- **搜索页 `/`**：搜索框 + 筛选器（主机/标签/平台/时间范围）+ 结果表格（时间、主机、平台、退出码 ✓/✗、一行命令 + 行内 `#标签`、☆ 星标）；点行在右侧抽屉查看完整命令与元信息（主机/平台/shell/用户/退出码/目录），就地加标签、写笔记、存为常用命令（别名/备注默认空）
- **常用命令页 `/favorites`**：表格列（别名、命令、备注、来源主机·时间、操作：复制/取消）；点行在右侧抽屉编辑别名和备注、复制、取消收藏；顶部有关键词过滤
- **地址簿页 `/hosts`**：表格列（地址:端口、命中次数、最近使用、首次出现、备注、复制）；点行在右侧抽屉查看详情、编辑备注、复制 ssh 命令
- **键盘操作**：`/` 聚焦搜索；`↑`/`↓` 选行；`Enter` 复制当前行命令；`f` 收藏/取消收藏（搜索页）；`Esc` 退出输入框或关闭抽屉
- **统计条**：页面顶部"今日 / 本周 / 累计命令数"，纯数字不做图表

### 6.3 部署方案（你的服务器，预检已全部确认可行）

```
~/cmdlog/                                # 部署目录（ubuntu 用户家目录，不动 /opt）
├── server/                              # 代码（仓库 server 部分的副本）
├── .venv/                               # venv：fastapi、uvicorn（不装系统包）
└── data/cmdlog.db                       # SQLite，权限 600

/etc/systemd/system/cmdlog-server.service   # 系统级服务（免密 sudo 已确认）
  User=ubuntu
  ExecStart=~/cmdlog/.venv/bin/uvicorn app.main:app --host 127.0.0.1 --port 8090
  Restart=always
```

- `install-server.sh` 幂等：建 venv → pip install → 写 service → enable + start → health 检查
- 8090 端口已确认空闲；**不动**你的 nginx/80、PostgreSQL、5173/7860 等现有服务；不做 apt 系统级安装

## 7. 一键安装体验（面向开源用户）

### 7.1 用户操作（全部所需）

```bash
git clone https://github.com/<你>/cmdlog
cd cmdlog/client
./install.sh          # Linux / Mac / Git Bash
.\install.ps1         # Windows PowerShell
```

### 7.2 安装脚本自动完成的事（用户不碰配置文件）

1. 探测当前 shell（bash / zsh / powershell）
2. 拷贝钩子 + CLI 脚本到 `~/.cmdlog/`
3. 启动配置向导（支持 `--server ubuntu@host --yes` 无人值守模式）：
   - 问服务器 SSH 地址
   - 测免密连通（`ssh -o BatchMode=yes ... true`），失败则引导执行 ssh-copy-id（问一次密码）
   - 测服务端可达（`ssh host "curl -s 127.0.0.1:8090/api/v1/health"`）
   - 生成 config.json
4. **自动**向 rc 文件追加 `source ~/.cmdlog/hook.xxx`：
   - 幂等：带标记注释 `# cmdlog hook`，重复运行不会写两遍
   - 修改前自动备份原文件（`rc.bak.时间戳`）
5. 打印完成摘要与「开个新终端即可生效」提示

### 7.3 Windows 特殊处理

- 兼容 PowerShell 5.1 与 7+ 的 `$PROFILE` 路径
- 检测执行策略：若为 Restricted，向导提示执行 `Set-ExecutionPolicy RemoteSigned -Scope CurrentUser`（用户级、无需管理员、可还原）
- 使用系统自带 ssh.exe / curl.exe（Win10 1809+ 内置），零额外依赖

## 8. 睡觉期间对你环境的改动清单（请重点审阅）

### 8.1 这台 Windows 机器

| # | 改动 | 如何撤销 |
|---|---|---|
| 1 | 新建 `~/.cmdlog/` 目录 | 删除目录 |
| 2 | PowerShell profile 追加一行 source（先自动备份） | 删掉该行或还原备份 |
| 3 | 若执行策略为 Restricted：`Set-ExecutionPolicy RemoteSigned -Scope CurrentUser` | `Set-ExecutionPolicy Restricted -Scope CurrentUser` |
| 4 | Git Bash `~/.bashrc` 追加一行 source（先备份，用于端到端测试） | 删掉该行 |

### 8.2 你的 Ubuntu 服务器（***.***.***.***）

| # | 改动 | 如何撤销 |
|---|---|---|
| 5 | 新建 `~/cmdlog/`（代码 + venv + 数据） | `rm -rf ~/cmdlog` |
| 6 | pip 安装 fastapi/uvicorn（**仅 venv 内**，不动系统包） | 删 venv 即可 |
| 7 | 新建 `/etc/systemd/system/cmdlog-server.service` 并 enable + start（sudo） | `sudo systemctl disable --now cmdlog-server && sudo rm 该文件` |
| 8 | 服务器 `~/.bashrc` 追加一行 source（先备份） | 删掉该行 |
| 9 | 测试期间产生的测试记录 | 测试完清库，留干净环境 |

### 8.3 明确不会碰的东西

你的 nginx/80 站点、PostgreSQL、5173/7860 服务、防火墙、腾讯云安全组、系统 apt 包、SSH 配置、known_hosts 之外的任何系统文件。**不开任何新端口。**

## 9. 验收标准（全部通过才算交付）

| # | 项目 | 验证方式 |
|---|---|---|
| A1 | 脱敏过滤有效 | 单测：10+ 敏感样例全部打码/丢弃，正常命令不受影响 |
| A2 | ingest 去重 | 同一批发送两次，第二次全部 duplicates，库里不新增 |
| A3 | 全文搜索 | FTS5 检索结果正确（不可用时 LIKE 降级也须通过） |
| A4 | 标签/笔记/地址簿 CRUD | pytest 覆盖全部 API |
| A5 | bash 钩子端到端 | Git Bash 模拟执行命令 → 入队 → flush → 服务器库 → 搜索 API 可查到 |
| A6 | PowerShell 钩子端到端 | 临时 profile 加载钩子模拟命令 → 入队 → ssh.exe flush → 服务器收到 |
| A7 | 断网韧性 | 指向不可达地址：命令只入队不丢；恢复后自动补传 |
| A8 | 安装器幂等 | 连跑两次 install，rc 文件只有一行标记，备份存在 |
| A9 | 服务自愈 | kill -9 uvicorn 进程，systemd 自动拉起 |
| A10 | 网页可用 | SSH 隧道下 curl 各页面/API 均返回正确内容 |
| A11 | 测试全绿 | 服务端 pytest + 客户端测试脚本全部通过 |
| A12 | README 可跟做 | 新人按 README 能在 10 分钟内完成部署 + 安装 |
| A13 | 常用命令 | 收藏某条命令 → 出现在 /favorites 页、别名和备注可写（默认为空）、可复制、取消收藏后消失（pytest 覆盖 API + 网页验证） |

## 10. 执行顺序（睡觉期间的里程碑）

| 顺序 | 内容 | 产出 |
|---|---|---|
| M0 | 验证服务器 Python 3.14 能装 fastapi/uvicorn（第一步就做，排除最大风险） | 依赖可行 |
| M1 | 仓库骨架 + git init + LICENSE(MIT) + .gitignore | 干净仓库结构 |
| M2 | 服务端核心：db / ingest / search / tags / notes / hosts / stats / health + pytest | API 可用 |
| M3 | 网页：搜索页 + 详情/标签/笔记 + 地址簿 + 统计条 | UI 可用 |
| M4 | 客户端：三平台钩子 + cmdlog CLI + 脱敏规则 + 单测 | 采集可用 |
| M5 | install.sh / install.ps1 + 配置向导 | 一键安装可用 |
| M6 | 部署到 ***.***.***.*** + systemd 服务 | 服务上线 |
| M7 | 三平台端到端测试（A1–A12）+ 修复 | 验收全过 |
| M8 | README（中/英）+ 文档整理 | 开源就绪 |
| M9 | git 提交（按语义分多个提交，方便你日后练 PR/rebase） | 待你 push |

## 11. 已知局限（README 会如实写明）

1. 多行命令（heredoc、反斜杠续行）可能记录不完整——三平台均为尽力而为
2. shell 被 kill -9 强杀时，最后一条未 flush 的命令可能延迟上报——队列在磁盘上，多数情况只是晚报不丢失
3. 每次 flush 有约 1 秒 SSH 握手开销，但完全异步，无感
4. 默认仍只监听 127.0.0.1、网页经 SSH 隧道访问；公网 HTTPS 为可选配置（README 2.5：nginx 443 + Let's Encrypt IP 证书 + 登录/邀请码），需要自己放行 443 并维护证书自动续期
5. PowerShell 5.1 的 Get-History 只记录交互提示符输入的命令，脚本内部命令不记

## 12. v2 方向（现在不做，仅记录）

- HTTP transport + token（无 SSH 权限的场景）
- 一键公网网址：已实现为可选步骤（README 2.5：nginx 443 反代 + Let's Encrypt IP 短证书 + 登录/邀请码）
- 学习看板：命令成功率、高频命令 TOP、每周新增命令数
- `cmdlog recall`：模糊搜索历史并填入当前命令行（增强版 Ctrl-R）
- 可插拔脱敏规则 / 系统密钥库集成

## 13. 风险与对策

| 风险 | 概率 | 对策 |
|---|---|---|
| Python 3.14 太新，fastapi/pydantic 装不上 | 低 | M0 第一步验证；备选：标准库 http.server 手写最小 API（协议与 UI 不变） |
| FTS5 未编译进 sqlite | 低 | 启动时检测，自动降级 LIKE 搜索 |
| PowerShell 执行策略拦截 profile | 中 | 向导检测并提示 RemoteSigned（CurrentUser 级，可还原） |
| Get-History / prompt 时机边界问题 | 中 | 单测覆盖；必要时改用 PSReadLine 事件方案 |
| 8090 将来被占 | 低 | 已确认当前空闲；config 可改端口 |

---

*文档完。确认无误后回复一声，我就开始施工；想改哪里（工具名、端口、部署路径、隧道访问方式等）直接指出来。*