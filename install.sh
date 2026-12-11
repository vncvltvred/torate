#!/usr/bin/env bash
# torate installer — provisions a switchable Tor proxy for torsocks with
# split tunneling, speed-tuned circuits, and throughput auto-throttling.
#
# Cross-distro / cross-init: platform detection, dependency auto-resolve and
# service-unit management live in lib/. This script is the provisioner; run
# bootstrap.sh for the full auto-resolve front door, or this directly once
# deps are present.
#
# Run from the repo root (or anywhere; it resolves its own location):
#   ./install.sh                 # user parts (scripts, fish funcs, hook) — no sudo
#   sudo ./install.sh            # + system parts: torrc.d/socks.conf, enable tor
#   ./install.sh --no-sudo       # force user parts only
#   ./install.sh --no-deps       # skip the dependency check/install
#
# Idempotent: safe to re-run. System pieces needing root are skipped (with a
# notice) when unprivileged, and picked up on a later sudo run.
#
# Installed layout:
#   ~/.local/bin/torate              main CLI
#   ~/.local/bin/torate-torify       rules-aware wrapper (PATH fallback)
#   ~/.config/fish/functions/*.fish      fish on/off + wrapper (if fish present)
#   ~/.config/torate/rules.conf      split-tunnel list (mode + hosts)
#   ~/.config/torate/hook.bash       bash shell hook (generated)
#   /etc/tor/torrc.d/socks.conf          speed-tuned tor drop-in      [root]
#   /etc/tor/torsocks.conf               torsocks endpoint pin        [root]
#   /usr/bin/torsocks                    nounset patch (if unpatched) [root]
#   tor service enabled + started (systemd/openrc/runit/s6/sv) [root]
set -euo pipefail

SRC="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
PREFIX="${TORATE_PREFIX:-$HOME/.local}"
CONFIG_DIR="${TORATE_DIR:-$HOME/.config/torate}"
SOCKS_PORT="${TORATE_SOCKS_PORT:-9050}"
export TORATE_SOCKS_PORT="$SOCKS_PORT"

# shellcheck source=lib/common.sh
. "$SRC/lib/common.sh"
# shellcheck source=lib/detect.sh
. "$SRC/lib/detect.sh"
# shellcheck source=lib/deps.sh
. "$SRC/lib/deps.sh"
# shellcheck source=lib/init-units.sh
. "$SRC/lib/init-units.sh"

# ---- args ------------------------------------------------------------------
NO_SUDO=0; NO_DEPS=0
for arg in "$@"; do
  case "$arg" in
    --no-sudo) NO_SUDO=1 ;;
    --no-deps) NO_DEPS=1 ;;
    --no-color) export NO_COLOR=1 ;;
    -h|--help) sed -n '2,26p' "$0"; exit 0 ;;
    *) die "unknown arg: $arg (see --help)" ;;
  esac
done

# ---- detect ----------------------------------------------------------------
ts_detect
[[ $NO_SUDO -eq 1 ]] && SUDO=""
HAVE_ROOT=false
[[ $EUID -eq 0 || -n "$SUDO" ]] && HAVE_ROOT=true

log "platform"
note "$(ts_detect_summary)"
note "init: $INIT   family: $DISTRO_FAMILY   pkg: $PKG"

# ------------------------------------------------------------- user scripts
log "installing scripts -> $PREFIX/bin"
install -Dm755 "$SRC/bin/torate"        "$PREFIX/bin/torate"
install -Dm755 "$SRC/bin/torate-torify" "$PREFIX/bin/torate-torify"
note "$PREFIX/bin/torate, $PREFIX/bin/torate-torify"
case ":$PATH:" in
  *":$PREFIX/bin:"*) : ;;
  *) warn "$PREFIX/bin not on PATH — add it: export PATH=\"$PREFIX/bin:\$PATH\"" ;;
esac

# ------------------------------------------------------------- fish functions
if command -v fish >/dev/null 2>&1; then
  log "installing fish functions -> $HOME/.config/fish/functions"
  install -Dm644 "$SRC/fish/functions/torate.fish" \
    "$HOME/.config/fish/functions/torate.fish"
  install -Dm644 "$SRC/fish/functions/torate-torify.fish" \
    "$HOME/.config/fish/functions/torate-torify.fish"
  note "torate.fish, torate-torify.fish"
else
  note "fish not present — bash hook only"
fi

# ------------------------------------------------------------- config + hook
log "seeding $CONFIG_DIR"
mkdir -p "$CONFIG_DIR"
if [[ ! -f "$CONFIG_DIR/rules.conf" ]]; then
  printf 'blacklist\n' > "$CONFIG_DIR/rules.conf"
  note "rules.conf (mode=blacklist, no hosts yet)"
else
  note "rules.conf already present — kept"
fi
if [[ -x "$PREFIX/bin/torate" ]]; then
  TORATE="$PREFIX/bin/torate"
  "$TORATE" hook >/dev/null 2>&1 && note "hook.bash generated + .bashrc wired" \
    || warn "torate hook failed — run it manually: torate hook"
fi

# ------------------------------------------------------------- dependencies
# (bootstrap.sh normally resolves these first; this is the safety net when
# install.sh is run standalone.)
if [[ $NO_DEPS -eq 0 ]]; then
  log "dependencies"
  ts_deps_plan
  if [[ ${#MISSING[@]} -eq 0 ]]; then
    note "satisfied"
  else
    ts_deps_install print
    if $HAVE_ROOT; then
      ts_deps_install install || warn "dep install incomplete — see above"
    else
      warn "missing and no root to install — run bootstrap.sh (or install manually):"
    fi
  fi
fi

# ----------------------------------------------------------------- system bits
if $HAVE_ROOT; then
  log "system: /etc/tor/torrc.d/socks.conf"
  _as_root install -Dm644 "$SRC/etc/tor/torrc.d/socks.conf" /etc/tor/torrc.d/socks.conf

  log "system: torsocks endpoint config"
  if [[ -f /etc/tor/torsocks.conf ]]; then
    if ! grep -qE '^[[:space:]]*TorAddress' /etc/tor/torsocks.conf; then
      _as_root cp -a /etc/tor/torsocks.conf /etc/tor/torsocks.conf.bak-torate
      printf '\n## torate: pinned endpoint\nTorAddress 127.0.0.1\nTorPort %s\n' "$SOCKS_PORT" \
        | _as_root tee -a /etc/tor/torsocks.conf >/dev/null
      note "appended TorAddress/TorPort pin (backed up)"
    else
      note "already pins TorAddress/TorPort — left as-is"
    fi
  else
    _as_root install -Dm644 "$SRC/etc/tor/torsocks.d/99-proxy.conf" /etc/tor/torsocks.conf
    note "installed fresh torsocks.conf"
  fi

  # ---------------------------------------------- torsocks nounset patch
  # torsocks' set_ld_preload does `case "$LD_PRELOAD"` which aborts under
  # `set -u` when unset. Patch the bare refs to ${LD_PRELOAD-}.
  TS_TOR_SOCKS_BIN="$(command -v torsocks 2>/dev/null || echo /usr/bin/torsocks)"
  if [[ -x "$TS_TOR_SOCKS_BIN" ]]; then
    if grep -q 'case "\${LD_PRELOAD-}"' "$TS_TOR_SOCKS_BIN" 2>/dev/null; then
      note "torsocks already nounset-patched"
    else
      _as_root cp -a "$TS_TOR_SOCKS_BIN" "${TS_TOR_SOCKS_BIN}.bak-torate"
      python3 - "$TS_TOR_SOCKS_BIN" <<'PYEOF'
import sys
p = sys.argv[1]
s = open(p).read()
subs = [
    ('\tcase "$LD_PRELOAD" in',            '\tcase "${LD_PRELOAD-}" in'),
    ('\t\t\texport LD_PRELOAD="${SHLIB}:$LD_PRELOAD"', '\t\t\texport LD_PRELOAD="${SHLIB}:${LD_PRELOAD-}"'),
    ('\t\t\texport LD_PRELOAD="$(printf \'%s\' "$LD_PRELOAD" | sed "s#$SHLIB *##")"',
     '\t\t\texport LD_PRELOAD="$(printf \'%s\' "${LD_PRELOAD-}" | sed "s#$SHLIB *##")"'),
    ('\t\t\tif [ -z "$LD_PRELOAD" ]; then', '\t\t\tif [ -z "${LD_PRELOAD-}" ]; then'),
    ('\t\t\tprintf \'%s="%s"\\n\' "LD_PRELOAD" "$LD_PRELOAD"',
     '\t\t\tprintf \'%s="%s"\\n\' "LD_PRELOAD" "${LD_PRELOAD-}"'),
]
n = 0
for old, new in subs:
    if old in s and new not in s:
        s = s.replace(old, new); n += 1
open(p, "w").write(s)
print(f"applied {n}/5 nounset substitutions")
PYEOF
      note "nounset patch applied (backup: ${TS_TOR_SOCKS_BIN}.bak-torate)"
    fi
  fi

  # ---------------------------------------- enable + start tor (any init)
  log "system: enabling + starting tor ($INIT)"
  ts_svc_enable_start || warn "tor enable/start returned non-zero — check $INIT status"
  if ts_svc_wait_socks 20; then
    note "tor active, SOCKS listening on 127.0.0.1:$SOCKS_PORT"
  else
    ts_svc_active && note "tor up, SOCKS :$SOCKS_PORT not answering yet — retry torate status" \
      || warn "tor not active — check your init: $INIT"
  fi
else
  log "system parts skipped (no root)"
  note "re-run as root to install torrc.d/socks.conf + enable tor ($INIT):"
  note "  sudo ./install.sh   (or: sudo ./bootstrap.sh)"
fi

# ------------------------------------------------------------------- summary
cat <<EOF

$($HAVE_ROOT && printf '\033[1;32m' || printf '\033[1;33m')Installed. Next steps:$($HAVE_ROOT && printf '\033[0m' || printf ' re-run with sudo for system parts.\033[0m')

  bash or fish, then:
    torate on                 # torify + auto throughput probe/rotate
    torate check              # confirm IsTor via check.torproject.org
    torate status             # tor + shell + mode + circuit state
    torate throttle           # hunt for a faster circuit (explicit)
    torate rules add HOST     # split-tunnel: bypass HOST (blacklist mode)
    torate help               # full usage

  Verify end to end:  test/smoke.sh
EOF