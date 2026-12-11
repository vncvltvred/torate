# lib/init-units.sh — tor service management across init systems.
#
# Exposes one API the installer/bootstrap calls, branching on $INIT:
#   ts_svc_enable_start   enable + start the tor daemon
#   ts_svc_enabled        is tor enabled at boot?
#   ts_svc_active          is tor running right now?
#   ts_svc_wait_socks      block until SOCKS :9050 answers (or timeout)
#
# Per-init strategy:
#   systemd  -> systemctl enable --now tor  (drop-in socks.conf is the config)
#   openrc   -> rc-update add tor default; rc-service tor start
#   runit    -> /etc/sv/tor symlinked into /etc/service (or sv_up)
#   s6       -> s6-rc / sv scan dir; falls back to launching tor under s6-svscan
#   sv/none  -> /etc/init.d/tor start | service tor start (best effort)
#
# The tor *config* (torrc.d/socks.conf) is installed separately by the caller;
# this module only owns lifecycle. All functions are idempotent.

# --- systemd ----------------------------------------------------------------
_ts_systemd() {
  systemctl enable --now tor 2>/dev/null \
    || { warn "systemctl enable --now tor failed"; return 1; }
}
_ts_systemd_enabled() { systemctl is-enabled tor >/dev/null 2>&1; }
_ts_systemd_active()  { systemctl is-active  tor >/dev/null 2>&1; }

# --- openrc -----------------------------------------------------------------
_ts_openrc() {
  if command -v rc-update >/dev/null 2>&1; then
    rc-update add tor default 2>/dev/null || true
  fi
  rc-service tor start 2>/dev/null || service tor start 2>/dev/null || true
}
_ts_openrc_enabled() { rc-update show 2>/dev/null | grep -qE '^\s*tor\s*\|'; }
_ts_openrc_active()  { rc-service tor status >/dev/null 2>&1; }

# --- runit ------------------------------------------------------------------
# runit needs a service dir. If the distro's tor package shipped /etc/sv/tor,
# symlink it in. Otherwise generate a minimal run script.
_ts_runit_ensure_sv() {
  [[ -d /etc/sv/tor ]] && return 0
  local sv=/etc/sv/tor
  mkdir -p "$sv"
  cat > "$sv/run" <<'RUN'
#!/bin/sh
exec tor -f /etc/tor/torrc
RUN
  chmod +x "$sv/run"
  note "runit: generated /etc/sv/tor/run"
}
_ts_runit() {
  _ts_runit_ensure_sv
  # Link into /etc/service if not already, else sv_up.
  if [[ -d /etc/service ]]; then
    [[ -e /etc/service/tor ]] || ln -s /etc/sv/tor /etc/service/tor
  fi
  command -v sv >/dev/null 2>&1 && sv up tor 2>/dev/null || true
}
_ts_runit_enabled() { [[ -e /etc/service/tor ]]; }
_ts_runit_active()  { command -v sv >/dev/null 2>&1 && [[ "$(sv status tor 2>/dev/null)" == *run* ]]; }

# --- s6 ---------------------------------------------------------------------
# s6-svscan style: a service dir under a scan directory. We generate one if the
# package didn't ship it, then bring it up. s6-rc users get the same dir if it's
# in the compiled database.
_ts_s6_ensure_service() {
  local scan="${SWITOR_S6_SCAN:-/etc/s6/sv}"
  local svc="$scan/tor"
  [[ -d "$svc" ]] && return 0
  mkdir -p "$svc"
  printf '#!/bin/sh\nexec tor -f /etc/tor/torrc\n' > "$svc/run" 2>/dev/null || true
  cat > "$svc/type" <<'T'
longrun
T
  chmod +x "$svc/run" 2>/dev/null || true
  note "s6: generated $svc (scan=$scan)"
}
_ts_s6() {
  _ts_s6_ensure_service
  if command -v s6-svc >/dev/null 2>&1; then
    local scan="${SWITOR_S6_SCAN:-/etc/s6/sv}"
    s6-svc -u "$scan/tor" 2>/dev/null || true
  fi
}
_ts_s6_enabled() { command -v s6-rc >/dev/null 2>&1 && s6-rc -a list 2>/dev/null | grep -qx tor; }
_ts_s6_active()  {
  local scan="${SWITOR_S6_SCAN:-/etc/s6/sv}"
  command -v s6-svc >/dev/null 2>&1 && [[ "$(s6-svc -x "$scan/tor" 2>/dev/null; echo $?)" == 0 ]]
}

# --- bare SysV / service ----------------------------------------------------
_ts_sv() {
  if [[ -x /etc/init.d/tor ]]; then
    /etc/init.d/tor start 2>/dev/null || true
  elif command -v service >/dev/null 2>&1; then
    service tor start 2>/dev/null || true
  else
    warn "no SysV init.d/tor and no 'service' — start tor manually"
  fi
}
_ts_sv_enabled() { [[ -x /etc/init.d/tor ]]; }
_ts_sv_active() {
  pgrep -x tor >/dev/null 2>&1 || pgrep -f '/usr/sbin/tor|/usr/bin/tor' >/dev/null 2>&1
}

# --- dispatchers ------------------------------------------------------------
ts_svc_enable_start() {
  case "$INIT" in
    systemd) _ts_systemd ;;
    openrc)  _ts_openrc ;;
    runit)   _ts_runit ;;
    s6)      _ts_s6 ;;
    sv|none) _ts_sv ;;
  esac
}
ts_svc_enabled() {
  case "$INIT" in
    systemd) _ts_systemd_enabled ;;
    openrc)  _ts_openrc_enabled ;;
    runit)   _ts_runit_enabled ;;
    s6)      _ts_s6_enabled ;;
    sv|none) _ts_sv_enabled ;;
  esac
}
ts_svc_active() {
  case "$INIT" in
    systemd) _ts_systemd_active ;;
    openrc)  _ts_openrc_active ;;
    runit)   _ts_runit_active ;;
    s6)      _ts_s6_active ;;
    sv|none) _ts_sv_active ;;
  esac
}

# Block until SOCKS answers. $1 = timeout seconds (default 20).
ts_svc_wait_socks() {
  local port="${SWITOR_SOCKS_PORT:-9050}" t="${1:-20}" i=0
  while (( i < t )); do
    if (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null; then
      exec 3>&- 3<&-
      return 0
    fi
    sleep 1; i=$((i+1))
  done
  return 1
}