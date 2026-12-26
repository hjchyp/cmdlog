#!/usr/bin/env bash
# cmdlog client tests (bash core + hook). Run: bash client/tests/run-tests.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
CLIENT="$(cd "$HERE/.." && pwd)"
ORIG_PATH="$PATH"
PASS=0; FAIL=0

ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1 ${2:-}"; }
assert_eq() {
  if [ "$1" = "$2" ]; then ok "$3"; else bad "$3" "(got: [$1] want: [$2])"; fi
}
assert_contains() {
  case "$1" in *"$2"*) ok "$3" ;; *) bad "$3" "(got: [$1] want substring: [$2])" ;; esac
}
assert_not_contains() {
  case "$1" in *"$2"*) bad "$3" "(still contains: [$2])" ;; *) ok "$3" ;; esac
}
qcount() {
  if [ -f "$__cmdlog_queue" ]; then wc -l < "$__cmdlog_queue" | tr -d ' '; else echo 0; fi
}

for p in python python3 py; do
  if command -v "$p" >/dev/null 2>&1; then PY="$p"; break; fi
done
PY="${PY:-python}"

FAKEBIN="$(mktemp -d)"
cat > "$FAKEBIN/ssh" <<'EOF'
#!/usr/bin/env bash
cat > "${FAKE_SSH_CAPTURE:-/dev/null}"
if [ "${FAKE_SSH_MODE:-ok}" = "ok" ]; then
  printf '{"accepted": 1, "duplicates": 0, "skipped": 0}\n'
  exit 0
fi
exit 255
EOF
chmod +x "$FAKEBIN/ssh"
cat > "$FAKEBIN/curl" <<'EOF'
#!/usr/bin/env bash
cat > "${FAKE_CURL_CAPTURE:-/dev/null}"
if [ "${FAKE_SSH_MODE:-ok}" = "ok" ]; then
  printf '{"accepted": 1, "duplicates": 0, "skipped": 0}\n'
  exit 0
fi
exit 22
EOF
chmod +x "$FAKEBIN/curl"

new_home() {
  TESTHOME="$(mktemp -d)"
  export HOME="$TESTHOME"
  mkdir -p "$HOME/.cmdlog"
  printf '{"server": "test@example.invalid", "ssh_port": 22, "flush_interval_sec": 10, "batch_max": 200}\n' > "$HOME/.cmdlog/config.json"
  printf '{"last_attempt": 9999999999, "fails": 0}\n' > "$HOME/.cmdlog/state.json"
  load_core
  PATH="$FAKEBIN:$ORIG_PATH"
  export FAKE_SSH_MODE=ok
  export FAKE_SSH_CAPTURE="$TESTHOME/captured.jsonl"
  : > "$FAKE_SSH_CAPTURE"
}
load_core() {
  unset __cmdlog_dir __cmdlog_queue __cmdlog_cfg __cmdlog_state __cmdlog_seen_first __cmdlog_last_hist __cmdlog_pending
  . "$CLIENT/cmdlog.sh"
}

echo "== redaction =="
new_home
r() { printf '%s' "$1" | __cmdlog_redact; }
assert_eq "$(r 'echo hello')" "echo hello" "plain command untouched"
assert_eq "$(r 'echo token=abc')" 'echo token=«redacted»' "token=abc masked"
assert_eq "$(r 'ls -la /etc/passwd')" "ls -la /etc/passwd" "passwd without = untouched"
assert_not_contains "$(r 'mysql -u root password=hunter2')" "hunter2" "password= masked"
assert_not_contains "$(r 'export API_KEY=abc123')" "abc123" "API_KEY= masked"
assert_not_contains "$(r 'curl -H "Authorization: Bearer xyz987"')" "xyz987" "Authorization: Bearer masked"
assert_eq "$(r 'curl -H "Authorization: Bearer xyz987"')" 'curl -H "Authorization:«redacted»"' "Authorization keeps trailing quote"
assert_eq "$(r 'export PASSWORD="my pass"')" 'export PASSWORD=«redacted»' "quoted value masked as a whole"
assert_eq "$(r 'mysql -u root password=hunter2')" 'mysql -u root password=«redacted»' "password= exact result"
assert_not_contains "$(r 'myapp --token=abc123 --run')" "abc123" "--token= masked"
assert_eq "$(r 'myapp --token=abc123 --run')" 'myapp --token=«redacted» --run' "--token= keeps following flag"
assert_not_contains "$(r 'sshpass -p secret123 ssh root@1.2.3.4')" "secret123" "sshpass -p masked"
assert_not_contains "$(r 'aws s3 ls --ak AKIAABCDEFGHIJKLMNOP')" "AKIAABCDEFGHIJKLMNOP" "AKIA key masked"
assert_not_contains "$(r 'export GH=ghp_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789')" "ghp_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789" "ghp_ token masked"
assert_not_contains "$(r 'echo sk-abcdefghijklmnopqrstuvwxyz123456')" "sk-abcdefghijklmnopqrstuvwxyz123456" "sk- key masked"
assert_not_contains "$(r 'curl -H xoxb-1234567890-abcdefghij')" "xoxb-1234567890-abcdefghij" "slack token masked"
out="$(printf 'echo -----BEGIN OPENSSH PRIVATE KEY-----' | __cmdlog_redact)"; rc=$?
assert_eq "$rc" "1" "private key header => drop (rc=1)"
assert_eq "$out" "" "private key header => empty output"
printf 'mysecret[0-9]+\n' > "$HOME/.cmdlog/redact.extra"
assert_not_contains "$(r 'echo mysecret42')" "mysecret42" "redact.extra pattern applied"
assert_eq "$(r 'echo mysecretXYZ')" "echo mysecretXYZ" "redact.extra non-matching untouched"

echo "== record / queue =="
new_home
__cmdlog_record_raw 'echo hello' 0 bash
__cmdlog_record_raw 'echo "quoted" back\slash' 7 bash
__cmdlog_record_raw $'echo a\necho b' '' bash
__cmdlog_record_raw 'echo token=abc' 0 bash
__cmdlog_record_raw "echo $(printf 'x%.0s' $(seq 1 9000))" 0 bash
n=$(wc -l < "$__cmdlog_queue" | tr -d ' ')
assert_eq "$n" "5" "5 records queued"
"$PY" - "$__cmdlog_queue" <<'PYEOF'
import json, re, sys
rows = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8")]
r = rows[0]
assert r["command"] == "echo hello", r
assert r["exit_code"] == 0 and r["shell"] == "bash", r
assert re.match(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$", r["ts_utc"]), r["ts_utc"]
assert r["platform"] in ("linux", "darwin", "windows", "other"), r
assert r["client_msg_id"] and r["host"] and r["uname"], r
assert rows[1]["command"] == 'echo "quoted" back\\slash', rows[1]
assert rows[1]["exit_code"] == 7, rows[1]
assert rows[2]["command"] == "echo a\necho b", rows[2]
assert rows[2]["exit_code"] is None, rows[2]
assert rows[3]["command"] == "echo token=«redacted»", rows[3]
assert len(rows[4]["command"]) == 8192 + len("…[truncated]") and rows[4]["command"].endswith("…[truncated]"), len(rows[4]["command"])
ids = {x["client_msg_id"] for x in rows}
assert len(ids) == 5, ids
print("ok   - queue JSONL parses and fields are correct")
PYEOF
if [ $? -ne 0 ]; then FAIL=$((FAIL + 1)); fi

echo "== skip / off / on =="
new_home
cmdlog skip >/dev/null
__cmdlog_record_raw 'echo skipped' 0 bash
assert_eq "$(qcount)" "0" "skip_next drops one command"
assert_eq "$( [ -f "$HOME/.cmdlog/skip_next" ] && echo yes || echo no)" "no" "skip_next flag consumed"
__cmdlog_record_raw 'echo kept' 0 bash
assert_eq "$(qcount)" "1" "next command recorded again"
cmdlog off >/dev/null
__cmdlog_record_raw 'echo dropped' 0 bash
assert_eq "$(qcount)" "1" "off pauses recording"
cmdlog on >/dev/null
__cmdlog_record_raw 'echo back' 0 bash
assert_eq "$(qcount)" "2" "on resumes recording"
st="$(cmdlog status)"
assert_contains "$st" "队列积压: 2" "status shows queue depth"

echo "== queue trim =="
new_home
yes '{"x":1}' | head -n 5005 > "$__cmdlog_queue"
__cmdlog_trim_queue
assert_eq "$(qcount)" "4000" "queue trimmed to 4000 lines"
assert_contains "$(cat "$HOME/.cmdlog/warn.log" 2>/dev/null)" "queue trimmed" "trim logged to warn.log"

echo "== flush =="
new_home
__cmdlog_record_raw 'echo one' 0 bash
__cmdlog_record_raw 'echo two' 0 bash
__cmdlog_flush; rc=$?
assert_eq "$rc" "0" "flush ok rc=0"
assert_eq "$(qcount)" "0" "queue emptied after flush"
assert_eq "$(wc -l < "$FAKE_SSH_CAPTURE" | tr -d ' ')" "2" "both records handed to ssh stdin"
assert_contains "$(cat "$HOME/.cmdlog/state.json")" '"fails": 0' "state fails reset to 0"
assert_contains "$(cat "$HOME/.cmdlog/state.json")" '"last_attempt": 1' "state last_attempt updated"

new_home
__cmdlog_record_raw 'echo one' 0 bash
__cmdlog_record_raw 'echo two' 0 bash
__cmdlog_record_raw 'echo three' 0 bash
sed -i 's/"batch_max": 200/"batch_max": 2/' "$HOME/.cmdlog/config.json"
__cmdlog_flush; rc=$?
assert_eq "$rc" "0" "batch flush rc=0"
assert_eq "$(qcount)" "1" "batch_max=2 leaves 1 line"
assert_contains "$(cat "$__cmdlog_queue")" "echo three" "the leftover is the 3rd record"

new_home
__cmdlog_record_raw 'echo one' 0 bash
export FAKE_SSH_MODE=fail
__cmdlog_flush; rc=$?
assert_eq "$rc" "1" "flush failure rc=1"
assert_eq "$(qcount)" "1" "queue retained on failure"
assert_contains "$(cat "$HOME/.cmdlog/state.json")" '"fails": 1' "state fails incremented"
export FAKE_SSH_MODE=ok
__cmdlog_flush; rc=$?
assert_eq "$rc" "0" "flush recovers after failure"
assert_eq "$(qcount)" "0" "queue emptied after recovery"

echo "== flush (local transport) =="
new_home
sed -i 's/"server": "test@example.invalid"/"server": "local"/' "$HOME/.cmdlog/config.json"
export FAKE_CURL_CAPTURE="$TESTHOME/curl-captured.jsonl"
: > "$FAKE_CURL_CAPTURE"
__cmdlog_record_raw 'echo local-one' 0 bash
__cmdlog_flush; rc=$?
assert_eq "$rc" "0" "local flush rc=0"
assert_eq "$(qcount)" "0" "local flush empties queue"
assert_contains "$(cat "$FAKE_CURL_CAPTURE")" "echo local-one" "local flush posted via curl"
unset FAKE_CURL_CAPTURE

echo "== hook.bash =="
out="$(bash -c 'PROMPT_COMMAND="echo pre"; . "$1"; . "$1"; echo "$PROMPT_COMMAND"' _ "$CLIENT/hook.bash")"
assert_eq "$out" "__cmdlog_prompt_cmd; echo pre" "PROMPT_COMMAND prepended once, user entry preserved"

new_home
cp "$CLIENT/cmdlog.sh" "$HOME/.cmdlog/cmdlog.sh"
printf '. "%s/hook.bash"\n' "$CLIENT" > "$HOME/rc"
printf 'echo cmdlog-hist-marker\n' | bash --rcfile "$HOME/rc" -i >/dev/null 2>&1
got=$(cat "$__cmdlog_queue")
assert_contains "$got" "cmdlog-hist-marker" "interactive bash hook recorded history entry"
assert_contains "$got" '"shell":"bash"' "recorded with shell=bash"

echo
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
