# cmdlog core library — sourced by hook.bash / hook.zsh. Works in bash and zsh.
# shellcheck shell=bash

__cmdlog_dir="${__cmdlog_dir:-$HOME/.cmdlog}"
__cmdlog_queue="$__cmdlog_dir/queue.jsonl"
__cmdlog_cfg="$__cmdlog_dir/config.json"
__cmdlog_state="$__cmdlog_dir/state.json"

_cmdlog_cfg_str() {
  [ -f "$__cmdlog_cfg" ] || return 0
  sed -n 's/.*"'"$1"'"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$__cmdlog_cfg" | head -n 1
}

_cmdlog_cfg_num() {
  [ -f "$__cmdlog_cfg" ] || return 0
  sed -n 's/.*"'"$1"'"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' "$__cmdlog_cfg" | head -n 1
}

_cmdlog_state_get() {
  [ -f "$__cmdlog_state" ] || return 0
  sed -n 's/.*"'"$1"'"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' "$__cmdlog_state" | head -n 1
}

_cmdlog_state_write() {
  printf '{"last_attempt": %s, "fails": %s}\n' "$1" "$2" > "$__cmdlog_state" 2>/dev/null || true
}

_cmdlog_uuid() {
  if [ -r /proc/sys/kernel/random/uuid ]; then
    cat /proc/sys/kernel/random/uuid
  else
    printf '%s-%s-%s-%s' "$(date +%s)" "$$" "${RANDOM:-0}" "${RANDOM:-0}"
  fi
}

# stdin -> stdout: escape a string for embedding inside a JSON string
__cmdlog_json_escape() {
  sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e "s/$(printf '\t')/\\\\t/g" -e 's/\r//g' \
    | awk 'NR>1{printf "\\n"} {printf "%s", $0}'
}

# stdin: raw command; stdout: redacted command; return 1 = drop the whole record
__cmdlog_redact() {
  local line
  line=$(cat)
  case "$line" in
    *"-----BEGIN "*"PRIVATE KEY-----"*) return 1 ;;
  esac
  # NOTE: kw/scheme are parenthesized -> they are capture groups; patterns below
  # number groups as: 1 = keyword token, 2 = kw alt, 3 = separator, 4 = scheme alt.
  local kw='([Pp][Aa][Ss][Ss][Ww][Oo][Rr][Dd]|[Pp][Aa][Ss][Ss][Ww][Dd]|[Pp][Ww][Dd]|[Ss][Ee][Cc][Rr][Ee][Tt]|[Tt][Oo][Kk][Ee][Nn]|[Aa][Pp][Ii][_-]?[Kk][Ee][Yy]|[Cc][Rr][Ee][Dd][Ee][Nn][Tt][Ii][Aa][Ll]|[Aa][Uu][Tt][Hh][Oo][Rr][Ii][Zz][Aa][Tt][Ii][Oo][Nn])'
  local scheme='([Bb][Ee][Aa][Rr][Ee][Rr]|[Bb][Aa][Ss][Ii][Cc]|[Tt][Oo][Kk][Ee][Nn]|[Dd][Ii][Gg][Ee][Ss][Tt]|[Nn][Ee][Gg][Oo][Tt][Ii][Aa][Tt][Ee])'
  local R='«redacted»'
  # value: double-quoted | single-quoted | bare (stops at quote so trailing quotes survive)
  local VAL='("[^"]*"|'
  VAL="${VAL}'[^']*'"
  VAL="${VAL}|[^[:space:]\"]+)"
  line=$(printf '%s' "$line" | sed -E \
    -e "s/([A-Za-z0-9_.-]*${kw}[A-Za-z0-9_.-]*)[[:space:]]*([=:])[[:space:]]*${scheme}[[:space:]]+${VAL}/\1\3${R}/g" \
    -e "s/([A-Za-z0-9_.-]*${kw}[A-Za-z0-9_.-]*)[[:space:]]*([=:])[[:space:]]*${VAL}/\1\3${R}/g" \
    -e "s/(--[A-Za-z0-9]*${kw}=?[[:space:]]*)[^[:space:]]+/\1${R}/g" \
    -e "s/(sshpass[[:space:]]+-p[[:space:]]+)[^[:space:]]+/\1${R}/g" \
    -e "s/AKIA[0-9A-Z]{16}/AKIA${R}/g" \
    -e "s/ghp_[A-Za-z0-9]{36}/ghp_${R}/g" \
    -e "s/sk-[A-Za-z0-9]{20,}/sk-${R}/g" \
    -e "s/xox[baprs]-[A-Za-z0-9-]{10,}/${R}/g")
  if [ -s "$__cmdlog_dir/redact.extra" ]; then
    local pat
    while IFS= read -r pat; do
      [ -z "$pat" ] && continue
      case "$pat" in \#*) continue ;; esac
      line=$(printf '%s' "$line" | sed -E "s/${pat}/${R}/g")
    done < "$__cmdlog_dir/redact.extra"
  fi
  printf '%s' "$line"
}

__cmdlog_trim_queue() {
  local n bytes
  n=$(wc -l < "$__cmdlog_queue" 2>/dev/null || echo 0)
  bytes=$(wc -c < "$__cmdlog_queue" 2>/dev/null || echo 0)
  n=$((n + 0)); bytes=$((bytes + 0))
  if [ "$n" -gt 5000 ] || [ "$bytes" -gt 10485760 ]; then
    tail -n 4000 "$__cmdlog_queue" > "$__cmdlog_queue.tmp" 2>/dev/null \
      && mv "$__cmdlog_queue.tmp" "$__cmdlog_queue"
    printf '%s queue trimmed (was %s lines / %s bytes, kept 4000 lines)\n' \
      "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$n" "$bytes" >> "$__cmdlog_dir/warn.log"
  fi
}

# Make a string valid UTF-8 (on Windows Git Bash, hostname/id may return GBK bytes).
__cmdlog_utf8_fix() {
  local s="$1"
  if printf '%s' "$s" | LC_ALL=C grep -q '[^ -~]'; then
    if ! printf '%s' "$s" | iconv -f UTF-8 -t UTF-8 >/dev/null 2>&1; then
      local conv
      conv=$(printf '%s' "$s" | iconv -f GBK -t UTF-8 2>/dev/null)
      if [ -n "$conv" ]; then s="$conv"; fi
    fi
    if ! printf '%s' "$s" | iconv -f UTF-8 -t UTF-8 >/dev/null 2>&1; then
      s=$(printf '%s' "$s" | LC_ALL=C tr -cd '\40-\176')
    fi
  fi
  printf '%s' "$s"
}

# __cmdlog_record_raw <command> <exit_code-or-empty> <shell>
__cmdlog_record_raw() {
  local cmd="$1" ec="$2" sh="$3"
  [ -f "$__cmdlog_dir/disabled" ] && return 0
  [ -n "$cmd" ] || return 0
  if [ -f "$__cmdlog_dir/skip_next" ]; then
    rm -f "$__cmdlog_dir/skip_next"
    return 0
  fi
  local red
  red=$(printf '%s' "$cmd" | __cmdlog_redact) || return 0
  [ -n "$red" ] || return 0
  if [ "${#red}" -gt 8192 ]; then
    red="${red:0:8192}…[truncated]"
  fi
  local now host user cwd plat esc_cmd esc_cwd esc_host esc_user rec
  now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  host=$(__cmdlog_utf8_fix "$(hostname 2>/dev/null || uname -n 2>/dev/null || echo unknown)")
  user=$(__cmdlog_utf8_fix "$(id -un 2>/dev/null || whoami 2>/dev/null || echo unknown)")
  [ -n "$host" ] || host=unknown
  [ -n "$user" ] || user=unknown
  cwd=$(__cmdlog_utf8_fix "${PWD:-}")
  case "$(uname -s 2>/dev/null)" in
    Linux) plat=linux ;;
    Darwin) plat=darwin ;;
    MINGW*|MSYS*|CYGWIN*) plat=windows ;;
    *) plat=other ;;
  esac
  esc_cmd=$(printf '%s' "$red" | __cmdlog_json_escape)
  esc_cwd=$(printf '%s' "$cwd" | __cmdlog_json_escape)
  esc_host=$(printf '%s' "$host" | __cmdlog_json_escape)
  esc_user=$(printf '%s' "$user" | __cmdlog_json_escape)
  case "$ec" in ''|*[!0-9]*) ec=null ;; esac
  rec=$(printf '{"client_msg_id":"%s","ts_utc":"%s","host":"%s","uname":"%s","cwd":"%s","shell":"%s","platform":"%s","command":"%s","exit_code":%s}' \
    "$(_cmdlog_uuid)" "$now" "$esc_host" "$esc_user" "$esc_cwd" "$sh" "$plat" "$esc_cmd" "$ec")
  printf '%s\n' "$rec" >> "$__cmdlog_queue"
  __cmdlog_trim_queue
}

# bash entry: reads the newest history entry, dedups by history number
__cmdlog_record_bash() {
  local ec="${1:-0}"
  [ -f "$__cmdlog_dir/disabled" ] && return 0
  local line hist_id cmd
  line=$(HISTTIMEFORMAT= builtin history 1 2>/dev/null) || line=""
  line="${line#"${line%%[![:space:]]*}"}"
  hist_id=0
  if [ -n "$line" ]; then
    hist_id="${line%%[[:space:]]*}"
    case "$hist_id" in ''|*[!0-9]*) hist_id=0 ;; esac
  fi
  # first prompt after shell start: baseline = newest history id already present
  if [ -z "${__cmdlog_seen_first:-}" ]; then
    __cmdlog_seen_first=1
    __cmdlog_last_hist="$hist_id"
    return 0
  fi
  [ "$hist_id" -le "${__cmdlog_last_hist:-0}" ] && return 0
  cmd="${line#"$hist_id"}"
  cmd="${cmd#"${cmd%%[![:space:]]*}"}"
  [ -n "$cmd" ] || return 0
  __cmdlog_last_hist="$hist_id"
  __cmdlog_record_raw "$cmd" "$ec" "bash"
}

# zsh entry: hook.zsh fills __cmdlog_pending from the zshaddhistory hook
__cmdlog_record_zsh() {
  local ec="${1:-0}"
  [ -f "$__cmdlog_dir/disabled" ] && return 0
  local cmd="${__cmdlog_pending:-}"
  __cmdlog_pending=""
  [ -n "$cmd" ] || return 0
  __cmdlog_record_raw "$cmd" "$ec" "zsh"
}

__cmdlog_maybe_flush() {
  [ -f "$__cmdlog_dir/disabled" ] && return 0
  [ -s "$__cmdlog_queue" ] || return 0
  local now last fails interval
  now=$(date +%s)
  last=$(_cmdlog_state_get last_attempt); last=${last:-0}
  fails=$(_cmdlog_state_get fails); fails=${fails:-0}
  interval=$(_cmdlog_cfg_num flush_interval_sec); interval=${interval:-10}
  if [ "$fails" -ge 3 ] && [ "$interval" -lt 60 ]; then interval=60; fi
  [ $((now - last)) -lt "$interval" ] && return 0
  ( __cmdlog_flush </dev/null >/dev/null 2>&1 & )
}

__cmdlog_flush() {
  [ -s "$__cmdlog_queue" ] || return 0
  local server port batch now fails lock
  server=$(_cmdlog_cfg_str server)
  [ -n "$server" ] || return 1
  port=$(_cmdlog_cfg_num ssh_port); port=${port:-22}
  batch=$(_cmdlog_cfg_num batch_max); batch=${batch:-200}
  now=$(date +%s)
  lock="$__cmdlog_dir/.flush.lock"
  if [ -f "$lock" ]; then
    local lts; lts=$(cat "$lock" 2>/dev/null); lts=${lts:-0}
    [ $((now - lts)) -lt 90 ] && return 1
    rm -f "$lock"
  fi
  printf '%s' "$now" > "$lock"
  fails=$(_cmdlog_state_get fails); fails=${fails:-0}
  local tmp="$__cmdlog_dir/.flush.batch.$$"
  head -n "$batch" "$__cmdlog_queue" > "$tmp" 2>/dev/null
  local sent
  sent=$(wc -l < "$tmp" 2>/dev/null || echo 0)
  sent=$((sent + 0))
  if [ "$sent" -eq 0 ]; then rm -f "$tmp" "$lock"; return 0; fi
  local out rc
  if [ "$server" = "local" ]; then
    # server host itself: POST straight to the loopback listener, no ssh needed
    out=$(curl -sS -m 10 -X POST -H 'Content-Type: application/x-ndjson' --data-binary @- \
      'http://127.0.0.1:8090/api/v1/ingest' < "$tmp" 2>/dev/null)
  else
    out=$(ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new -p "$port" "$server" \
      'curl -sS -m 10 -X POST -H "Content-Type: application/x-ndjson" --data-binary @- http://127.0.0.1:8090/api/v1/ingest' < "$tmp" 2>/dev/null)
  fi
  rc=$?
  rm -f "$tmp" "$lock"
  if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -q '"accepted"'; then
    # drop only the lines actually sent; keep anything appended while we were flushing
    tail -n +"$((sent + 1))" "$__cmdlog_queue" > "$__cmdlog_queue.tmp" 2>/dev/null \
      && mv "$__cmdlog_queue.tmp" "$__cmdlog_queue"
    _cmdlog_state_write "$now" 0
    return 0
  fi
  _cmdlog_state_write "$now" "$((fails + 1))"
  return 1
}

cmdlog() {
  case "${1:-}" in
    status|st)
      local qn srv last fails st
      qn=$(wc -l < "$__cmdlog_queue" 2>/dev/null || echo 0)
      srv=$(_cmdlog_cfg_str server)
      last=$(_cmdlog_state_get last_attempt); last=${last:-0}
      fails=$(_cmdlog_state_get fails); fails=${fails:-0}
      if [ -f "$__cmdlog_dir/disabled" ]; then st="已暂停 (cmdlog on 恢复)"; else st="记录中"; fi
      echo "cmdlog 状态"
      echo "  目录:     $__cmdlog_dir"
      echo "  服务器:   ${srv:-（未配置）}"
      echo "  记录状态: $st"
      echo "  队列积压: $((qn + 0)) 条"
      echo "  上次上报: $last (unix 时间戳)"
      echo "  连续失败: $fails"
      ;;
    flush)
      if __cmdlog_flush; then echo "上报成功"; else echo "上报失败（检查网络 / ssh 免密 / 服务端是否在跑）"; fi
      ;;
    skip)
      : > "$__cmdlog_dir/skip_next"
      echo "下一条命令不会被记录"
      ;;
    on)
      rm -f "$__cmdlog_dir/disabled"
      echo "已恢复记录"
      ;;
    off)
      : > "$__cmdlog_dir/disabled"
      echo "已暂停记录（cmdlog on 恢复）"
      ;;
    *)
      echo "用法: cmdlog status|flush|skip|on|off"
      ;;
  esac
}