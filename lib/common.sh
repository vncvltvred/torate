# lib/common.sh — shared logging + small helpers.
# Sourced by install.sh / bootstrap.sh.

_ts_color() { [[ -t 1 && "${NO_COLOR:-}" == "" ]]; }

log()  { if _ts_color; then printf '\033[1;36m==>\033[0m %s\n' "$*"; else printf '==> %s\n' "$*"; fi; }
note() { printf '    %s\n' "$*"; }
warn() { if _ts_color; then printf '\033[1;33m[!]\033[0m %s\n' "$*" >&2; else printf '[!] %s\n' "$*" >&2; fi; }
die()  { warn "$*"; exit 1; }

# Run a command as root if we have root or sudo; otherwise just run it (for
# read-only probes). $SUDO is set by detect.sh.
_as_root() {
  if [[ $EUID -eq 0 ]]; then "$@"
  elif [[ -n "${SUDO:-}" ]]; then $SUDO "$@"
  else "$@"
  fi
}