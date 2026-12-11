#!/usr/bin/env bash
# bootstrap.sh — one-shot entry point for ANY distro / init system.
#
# Detects the platform, auto-resolves dependencies (tor, torsocks, curl,
# python3) with the right package manager, then hands off to install.sh which
# provisions the scripts + service units for the detected init system.
#
# Usage:
#   ./bootstrap.sh                 # detect, resolve deps, install (asks for sudo)
#   ./bootstrap.sh --no-deps       # skip dependency install (assume present)
#   ./bootstrap.sh --dry-run       # show the plan (packages + units), install nothing
#   ./bootstrap.sh --install-fish  # also install fish if missing
#   ./bootstrap.sh --no-sudo       # user parts only (no root system bits)
#
# Env overrides: TORATE_PREFIX, TORATE_DIR, TORATE_SOCKS_PORT,
#                TORATE_S6_SCAN, NO_COLOR.
set -euo pipefail

# ---- self-fetch (for `curl … | bash`) --------------------------------------
# When this script is piped on stdin there is no file for BASH_SOURCE/$0 to
# point at, so HERE would resolve to "" and the lib/*.sh sources would fail.
# Detect that (or a missing lib/ next to us) and pull the repo tarball into a
# temp dir, then re-exec the real bootstrap.sh from there with our args.
TORATE_REPO="${TORATE_REPO:-https://git.vncvltv.red/vncvltvred/torate}"
TORATE_REF="${TORATE_REF:-main}"

_torate_selffetch() {
  local here
  here="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]:-}")")" 2>/dev/null && pwd || true)"
  # Already have a real tree with lib/? nothing to do.
  [[ -n "$here" && -f "$here/lib/common.sh" ]] && return 1
  command -v curl >/dev/null 2>&1 || { echo "bootstrap: need curl to self-fetch" >&2; return 1; }
  command -v tar  >/dev/null 2>&1 || { echo "bootstrap: need tar to self-fetch"  >&2; return 1; }
  local tmp dst
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/torate.XXXXXX")"
  echo "bootstrap: fetching $TORATE_REPO (ref $TORATE_REF) ..." >&2
  if ! curl -fsSL --max-time 120 "$TORATE_REPO/archive/$TORATE_REF.tar.gz" -o "$tmp/torate.tar.gz"; then
    rm -rf "$tmp"; echo "bootstrap: fetch failed" >&2; return 1
  fi
  tar -xzf "$tmp/torate.tar.gz" -C "$tmp"
  dst="$(find "$tmp" -maxdepth 2 -name bootstrap.sh -print -quit 2>/dev/null)"
  [[ -n "$dst" ]] || { rm -rf "$tmp"; echo "bootstrap: bootstrap.sh not in archive" >&2; return 1; }
  rm -f "$tmp/torate.tar.gz"
  echo "bootstrap: installed tree at $(dirname "$dst")" >&2
  exec bash "$dst" "$@"
}

# Run self-fetch only when invoked from stdin (piped) or without a lib/ tree.
if [[ -z "${BASH_SOURCE[0]:-}" || ! -f "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/lib/common.sh" ]]; then
  _torate_selffetch "$@"
fi

HERE="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
# shellcheck source=lib/common.sh
. "$HERE/lib/common.sh"
# shellcheck source=lib/detect.sh
. "$HERE/lib/detect.sh"
# shellcheck source=lib/deps.sh
. "$HERE/lib/deps.sh"
# shellcheck source=lib/init-units.sh
. "$HERE/lib/init-units.sh"

# ---- args ------------------------------------------------------------------
DRY_RUN=0; NO_DEPS=0; NO_SUDO=0; export TS_INSTALL_FISH=0
for arg in "$@"; do
  case "$arg" in
    --dry-run|-n)     DRY_RUN=1 ;;
    --no-deps)        NO_DEPS=1 ;;
    --no-sudo)        NO_SUDO=1 ;;
    --install-fish)   TS_INSTALL_FISH=1 ;;
    --no-color)       export NO_COLOR=1 ;;
    -h|--help)        sed -n '2,20p' "$0"; exit 0 ;;
    *) die "unknown arg: $arg (see --help)" ;;
  esac
done
export TS_INSTALL_FISH

# ---- detect ----------------------------------------------------------------
ts_detect
[[ $NO_SUDO -eq 1 ]] && SUDO=""

log "platform"
note "$(ts_detect_summary)"
case "$INIT" in
  systemd) note "init: systemd (systemctl)" ;;
  openrc)  note "init: OpenRC (rc-service/rc-update)" ;;
  runit)   note "init: runit (sv)" ;;
  s6)      note "init: s6 (s6-svc/s6-rc)" ;;
  sv)      note "init: SysV init.d / service" ;;
  none)    note "init: none detected — tor started manually" ;;
esac
case "$DISTRO_FAMILY" in
  fedora) note "family: Fedora/RHEL — dnf" ;;
  debian) note "family: Debian/Ubuntu — apt" ;;
  arch)   note "family: Arch — pacman" ;;
  suse)   note "family: openSUSE — zypper" ;;
  alpine) note "family: Alpine — apk (community repo for torsocks)" ;;
  void)   note "family: Void — xbps" ;;
  gentoo) note "family: Gentoo — emerge" ;;
  *)      note "family: unknown — will probe PM" ;;
esac

# ---- dependencies ----------------------------------------------------------
if [[ $NO_DEPS -eq 1 ]]; then
  log "dependencies"
  note "skipped (--no-deps)"
  ts_deps_plan
  [[ ${#MISSING[@]} -gt 0 ]] && warn "still missing: ${MISSING[*]}"
else
  log "dependencies"
  ts_deps_plan
  if [[ ${#MISSING[@]} -eq 0 && $TS_INSTALL_FISH -ne 1 ]]; then
    note "all present (tor, torsocks, curl, python3)"
  else
    note "to install:"
    ts_deps_install print
    if [[ $DRY_RUN -eq 1 ]]; then
      note "(dry-run — not installing)"
    else
      ts_deps_install install || warn "dep install incomplete — see message above"
    fi
  fi
fi

# ---- show unit plan --------------------------------------------------------
log "service units"
case "$INIT" in
  systemd) note "unit: systemctl enable --now tor  (config: /etc/tor/torrc.d/socks.conf)" ;;
  openrc)  note "unit: rc-update add tor default; rc-service tor start" ;;
  runit)   note "unit: /etc/sv/tor -> /etc/service/tor; sv up tor" ;;
  s6)      note "unit: ${TORATE_S6_SCAN:-/etc/s6/sv}/tor under s6-svscan" ;;
  sv|none) note "unit: /etc/init.d/tor start (or service tor start)" ;;
esac

if [[ $DRY_RUN -eq 1 ]]; then
  log "dry-run complete — nothing installed"
  note "re-run without --dry-run to provision"
  exit 0
fi

# ---- hand off to install.sh ------------------------------------------------
log "provisioning"
if [[ $NO_SUDO -eq 1 ]]; then
  exec "$HERE/install.sh" --no-sudo
else
  # install.sh decides sudo on its own (EUID/sudo); just run it.
  exec "$HERE/install.sh"
fi