# cmdlog zsh hook — sourced from ~/.zshrc (installer appends one line).
# zshaddhistory captures the raw line; precmd records it with the exit code and flushes.

if [[ -n "${__cmdlog_hook_loaded:-}" ]]; then
  return 0
fi
__cmdlog_hook_loaded=1

if [[ -r "$HOME/.cmdlog/cmdlog.sh" ]]; then
  source "$HOME/.cmdlog/cmdlog.sh"
fi

__cmdlog_zshaddhistory() {
  __cmdlog_pending="${1%$'\n'}"
  return 0
}

__cmdlog_precmd() {
  local ec=$?
  __cmdlog_record_zsh "$ec" 2>/dev/null
  __cmdlog_maybe_flush 2>/dev/null
  return $ec
}

autoload -Uz add-zsh-hook
add-zsh-hook zshaddhistory __cmdlog_zshaddhistory
add-zsh-hook precmd __cmdlog_precmd
