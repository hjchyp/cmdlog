# cmdlog bash hook — sourced from ~/.bashrc (installer appends one line).
# Records each interactive command to ~/.cmdlog/queue.jsonl; flushes in background via ssh.

if [ -n "${__cmdlog_hook_loaded:-}" ]; then
  return 0
fi
__cmdlog_hook_loaded=1

if [ -r "$HOME/.cmdlog/cmdlog.sh" ]; then
  . "$HOME/.cmdlog/cmdlog.sh"
fi

__cmdlog_prompt_cmd() {
  local __cmdlog_ec=$?
  __cmdlog_record_bash "$__cmdlog_ec" 2>/dev/null
  __cmdlog_maybe_flush 2>/dev/null
  return "$__cmdlog_ec"
}

case ";${PROMPT_COMMAND:-};" in
  *";__cmdlog_prompt_cmd;"*) ;;
  *)
    if [ -n "${PROMPT_COMMAND:-}" ]; then
      PROMPT_COMMAND="__cmdlog_prompt_cmd; $PROMPT_COMMAND"
    else
      PROMPT_COMMAND="__cmdlog_prompt_cmd"
    fi
    ;;
esac
