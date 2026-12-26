import re

REDACTED = "«redacted»"

# Defense-in-depth: the client redacts before enqueue; this is a second pass.
_KW = r"(?:password|passwd|pwd|secret|token|api[_-]?key|apikey|credential|authorization)"
_SCHEME_RE = re.compile(
    r"(?i)([A-Za-z0-9_.-]*" + _KW + r"[A-Za-z0-9_.-]*)[ \t]*([=:])[ \t]*(?:bearer|basic|token|digest|negotiate)[ \t]+\S+"
)
_KV_RE = re.compile(
    r"(?i)([A-Za-z0-9_.-]*" + _KW + r"[A-Za-z0-9_.-]*)[ \t]*([=:])[ \t]*\S+"
)
_FLAG_RE = re.compile(r"(?i)(--[A-Za-z0-9]*" + _KW + r"=?[ \t]*)\S+")
_SSHPASS_RE = re.compile(r"(?i)(\bsshpass\s+-p\s+)\S+")
_AKIA_RE = re.compile(r"\bAKIA[0-9A-Z]{16}\b")
_GHP_RE = re.compile(r"\bghp_[A-Za-z0-9]{36}\b")
_SK_RE = re.compile(r"\bsk-[A-Za-z0-9]{20,}\b")
_XOX_RE = re.compile(r"\bxox[baprs]-[A-Za-z0-9-]{10,}\b")
_PRIVATE_KEY_RE = re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----")


def hard_drop(command: str) -> bool:
    return bool(_PRIVATE_KEY_RE.search(command))


def redact(command: str) -> str:
    command = _SCHEME_RE.sub(lambda m: m.group(1) + m.group(2) + REDACTED, command)
    command = _KV_RE.sub(lambda m: m.group(1) + m.group(2) + REDACTED, command)
    command = _FLAG_RE.sub(lambda m: m.group(1) + REDACTED, command)
    command = _SSHPASS_RE.sub(lambda m: m.group(1) + REDACTED, command)
    command = _AKIA_RE.sub("AKIA" + REDACTED, command)
    command = _GHP_RE.sub("ghp_" + REDACTED, command)
    command = _SK_RE.sub("sk-" + REDACTED, command)
    command = _XOX_RE.sub(REDACTED, command)
    return command