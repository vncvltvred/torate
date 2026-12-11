# lib/detect.sh — platform detection.
#
# Sets, for the rest of the install:
#   DISTRO_ID        normalised ID from /etc/os-release (fedora, debian, arch, ...)
#   DISTRO_LIKE      space-separated ID_LIKE chain (e.g. "rhel fedora")
#   DISTRO_FAMILY    one of: fedora | debian | arch | suse | alpine | void | gentoo | unknown
#   PKG              package manager: dnf | yum | apt | pacman | zypper | apk | xbps | emerge | none
#   PKG_HAS          whether PKG can actually run (command exists)
#   INIT             one of: systemd | openrc | runit | s6 | sv | none
#   INIT_HAS         whether the init tooling is present
#   SUDO             "sudo" prefix (empty if already root), "" if --no-sudo
#
# Sourced by bootstrap.sh / install.sh. Pure detection; no side effects beyond
# reading /etc/os-release and probing commands.

# --- os-release parsing -----------------------------------------------------
_ts_parse_osrelease() {
  local f=/etc/os-release
  [[ -r "$f" ]] || f=/usr/lib/os-release
  DISTRO_ID=""; DISTRO_LIKE=""
  if [[ -r "$f" ]]; then
    # shellcheck disable=SC1090
    local line id="" idlike=""
    while IFS= read -r line; do
      case "$line" in
        ID=*)      id="${line#ID=}";      id="${id//\"/}" ;;
        ID_LIKE=*) idlike="${line#ID_LIKE=}"; idlike="${idlike//\"/}" ;;
      esac
    done < "$f"
    DISTRO_ID="$id"; DISTRO_LIKE="$idlike"
  fi
}

# --- distro family ----------------------------------------------------------
_ts_distro_family() {
  _ts_parse_osrelease
  local id="$DISTRO_ID" like=" $DISTRO_LIKE "
  case "$id" in
    fedora)              DISTRO_FAMILY=fedora ;;
    rhel|centos|rocky|almalinux|ol) DISTRO_FAMILY=fedora ;;
    debian|ubuntu)       DISTRO_FAMILY=debian ;;
    arch|manjaro|endeavouros) DISTRO_FAMILY=arch ;;
    opensuse*|suse)      DISTRO_FAMILY=suse ;;
    alpine)              DISTRO_FAMILY=alpine ;;
    void)                DISTRO_FAMILY=void ;;
    gentoo)              DISTRO_FAMILY=gentoo ;;
    *)
      # Fall back to ID_LIKE.
      case "$like" in
        *" fedora "*|*" rhel "*|*" centos "*) DISTRO_FAMILY=fedora ;;
        *" debian "*)                          DISTRO_FAMILY=debian ;;
        *" arch "*)                            DISTRO_FAMILY=arch ;;
        *" openSUSE "*|*" suse "*)             DISTRO_FAMILY=suse ;;
        *)                                     DISTRO_FAMILY=unknown ;;
      esac ;;
  esac
}

# --- package manager --------------------------------------------------------
_ts_pkg_manager() {
  if   command -v dnf    >/dev/null 2>&1; then PKG=dnf
  elif command -v yum    >/dev/null 2>&1; then PKG=yum
  elif command -v apt-get >/dev/null 2>&1; then PKG=apt
  elif command -v pacman >/dev/null 2>&1; then PKG=pacman
  elif command -v zypper >/dev/null 2>&1; then PKG=zypper
  elif command -v apk    >/dev/null 2>&1; then PKG=apk
  elif command -v xbps-install >/dev/null 2>&1; then PKG=xbps
  elif command -v emerge >/dev/null 2>&1; then PKG=emerge
  else PKG=none
  fi
  PKG_HAS=0
  [[ "$PKG" != none ]] && PKG_HAS=1
}

# --- init system ------------------------------------------------------------
_ts_init_system() {
  # systemd: /run/systemd/system is the canonical runtime marker.
  if [[ -d /run/systemd/system ]] && command -v systemctl >/dev/null 2>&1; then
    INIT=systemd; INIT_HAS=1; return
  fi
  if command -v rc-service >/dev/null 2>&1 && [[ -d /etc/init.d || -d /etc/runlevels ]]; then
    INIT=openrc; INIT_HAS=1; return
  fi
  # runit: sv exists AND a service dir is managed (e.g. /etc/service or /etc/sv).
  if command -v sv >/dev/null 2>&1 && { [[ -d /etc/service ]] || [[ -d /etc/sv ]]; }; then
    INIT=runit; INIT_HAS=1; return
  fi
  # s6 (s6-svscan / s6-rc).
  if command -v s6-svc >/dev/null 2>&1 || command -v s6-rc >/dev/null 2>&1; then
    INIT=s6; INIT_HAS=1; return
  fi
  # Bare SysV init.d scripts (no rc-service/sv).
  if command -v service >/dev/null 2>&1 || [[ -d /etc/init.d ]]; then
    INIT=sv; INIT_HAS=1; return
  fi
  INIT=none; INIT_HAS=0
}

# --- sudo prefix ------------------------------------------------------------
_ts_sudo() {
  SUDO=""
  if [[ $EUID -ne 0 ]] && command -v sudo >/dev/null 2>&1; then SUDO="sudo"; fi
  if [[ $EUID -ne 0 ]] && [[ -z "$SUDO" ]] && [[ "${TORATE_ASSUME_ROOT:-}" != 1 ]]; then
    : # unprivileged, no sudo — system steps will be offered/skipped
  fi
}

# --- master entry -----------------------------------------------------------
ts_detect() {
  _ts_distro_family
  _ts_pkg_manager
  _ts_init_system
  _ts_sudo
  export DISTRO_ID DISTRO_LIKE DISTRO_FAMILY PKG PKG_HAS INIT INIT_HAS SUDO
}

# Human-readable one-liner for logs.
ts_detect_summary() {
  printf 'distro=%s (family=%s) pkg=%s init=%s sudo=%s\n' \
    "${DISTRO_ID:-?}" "${DISTRO_FAMILY:-?}" "${PKG:-none}" "${INIT:-none}" \
    "${SUDO:-<none>}"
}