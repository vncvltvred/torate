# lib/deps.sh — dependency auto-resolve across distros.
#
# Required binaries: tor, torsocks, curl, python3. fish is optional (only if
# the user has fish). torrc.d/socks.conf wants a `tor` that reads torrc.d —
# all mainstream builds do.
#
# ts_deps_plan      -> fills MISSING[] with the binaries not on PATH
# ts_deps_packages  -> echoes the package names to install, per family/PM
# ts_deps_install   -> installs MISSING via the detected PM (or prints the cmd)
#
# Sourced by bootstrap.sh / install.sh.

# Per-family package name for each logical dependency. Order: tor, torsocks,
# curl, python3. fish appended only when requested.
_ts_pkg_for() {
  # $1 = family, $2 = logical dep, $3 = pm (for the few that differ by PM)
  local fam="$1" dep="$2" pm="${3:-$PKG}"
  case "$dep" in
    tor)
      case "$fam" in
        fedora|debian|arch|alpine|void) echo tor ;;
        suse)  echo tor ;;
        gentoo) echo "net-vpn/tor" ;;
        *) echo tor ;;
      esac ;;
    torsocks)
      case "$fam" in
        fedora)  echo torsocks ;;
        debian)
          # Debian/Ubuntu: socks5-torsocks (modern) or torsocks (older).
          if [[ "$pm" == apt ]]; then echo socks5-torsocks; else echo torsocks; fi ;;
        arch)    echo torsocks ;;
        alpine)  echo torsocks ;;
        suse)    echo torsocks ;;
        void)    echo torsocks ;;
        gentoo)  echo "net-vpn/torsocks" ;;
        *) echo torsocks ;;
      esac ;;
    curl)
      case "$fam" in
        fedora) echo curl ;;
        debian) echo curl ;;
        arch)   echo curl ;;
        alpine) echo curl ;;
        suse)   echo curl ;;
        void)   echo curl ;;
        gentoo) echo "net-misc/curl" ;;
        *) echo curl ;;
      esac ;;
    python3)
      case "$fam" in
        fedora) echo python3 ;;
        debian) echo python3 ;;
        arch)   echo python ;;
        alpine) echo python3 ;;
        suse)   echo python3 ;;
        void)   echo python3 ;;
        gentoo) echo "dev-lang/python" ;;
        *) echo python3 ;;
      esac ;;
    fish)
      case "$fam" in
        fedora) echo fish ;;
        debian) echo fish ;;
        arch)   echo fish ;;
        alpine) echo fish ;;
        suse)   echo fish ;;
        void)   echo fish ;;
        gentoo) echo "app-shells/fish" ;;
        *) echo fish ;;
      esac ;;
  esac
}

# Alpine quirk: torsocks lives in community; ensure the repo line exists.
_ts_alpine_repo_ready() {
  [[ "$DISTRO_FAMILY" == alpine ]] || return 0
  grep -qE '^[[:space:]]*https?://dl-cdn.alpinelinux.org[^ ]*/(community|v[0-9.]+/community)' /etc/apk/repositories 2>/dev/null
}

# Fill MISSING[] with required binaries not on PATH.
ts_deps_plan() {
  MISSING=()
  local b
  for b in tor torsocks curl python3; do
    command -v "$b" >/dev/null 2>&1 || MISSING+=("$b")
  done
  # fish only matters if the user actually runs it.
  TS_FISH_WANTED=0
  command -v fish >/dev/null 2>&1 && TS_FISH_WANTED=1
  return 0
}

# Echo the package names needed for the current MISSING[] set.
ts_deps_packages() {
  local out=() dep
  # Map missing binaries -> package names, dedup.
  for dep in "${MISSING[@]}"; do
    local p; p="$(_ts_pkg_for "$DISTRO_FAMILY" "$dep")"
    [[ " ${out[*]} " == *" $p "* ]] || out+=("$p")
  done
  if [[ ${TS_FISH_WANTED:-0} -eq 1 ]]; then
    # fish present but we may still want it — only add if user asked.
    [[ "${TS_INSTALL_FISH:-0}" -eq 1 ]] && out+=("$(_ts_pkg_for "$DISTRO_FAMILY" fish)")
  fi
  printf '%s\n' "${out[@]}"
}

# Install packages. $1 = "install" (default) | "print" (just show the command).
ts_deps_install() {
  local mode="${1:-install}"
  ts_deps_plan
  if [[ ${#MISSING[@]} -eq 0 && "${TS_INSTALL_FISH:-0}" -ne 1 ]]; then
    note "deps satisfied (tor, torsocks, curl, python3 all present)"
    return 0
  fi
  if [[ ${#MISSING[@]} -gt 0 ]]; then
    note "missing: ${MISSING[*]}"
  fi

  # Build the package list.
  local -a pkgs=()
  local p
  while IFS= read -r p; do [[ -n "$p" ]] && pkgs+=("$p"); done < <(ts_deps_packages)
  if [[ ${#pkgs[@]} -eq 0 ]]; then
    note "nothing to install"; return 0
  fi

  # Alpine: make sure community is enabled for torsocks.
  if [[ "$DISTRO_FAMILY" == alpine ]] && ! _ts_alpine_repo_ready; then
    note "alpine: enabling community repo (torsocks lives there)"
    [[ "$mode" == install ]] && sed -i '/\/community/d' /etc/apk/repositories 2>/dev/null \
      && echo "https://dl-cdn.alpinelinux.org/alpine/v$(cut -d. -f1,2 /etc/alpine-release 2>/dev/null || echo 3.20)/community" >> /etc/apk/repositories
  fi

  # Compose the install command per PM.
  local cmd
  case "$PKG" in
    dnf)    cmd="dnf install -y ${pkgs[*]}" ;;
    yum)    cmd="yum install -y ${pkgs[*]}" ;;
    apt)    cmd="apt-get install -y ${pkgs[*]}" ;;
    pacman) cmd="pacman -S --needed --noconfirm ${pkgs[*]}" ;;
    zypper) cmd="zypper install -y ${pkgs[*]}" ;;
    apk)    cmd="apk add ${pkgs[*]}" ;;
    xbps)   cmd="xbps-install -y ${pkgs[*]}" ;;
    emerge) cmd="emerge --noreplace ${pkgs[*]}" ;;
    *)      cmd="<package manager> install ${pkgs[*]}" ;;
  esac

  if [[ "$mode" == print ]]; then
    printf '    %s\n' "$cmd"
    return 0
  fi

  # Debian family: apt-get update first if lists look stale/empty.
  if [[ "$PKG" == apt ]]; then
    local lists
    lists="$(compgen -G '/var/lib/apt/lists/*Packages*' 2>/dev/null || true)"
    if [[ -z "$lists" ]]; then
      note "apt: refreshing package lists"
      ${SUDO:-} apt-get update -y >/dev/null 2>&1 || true
    fi
  fi

  note "installing: ${pkgs[*]}"
  if [[ -n "$SUDO" || $EUID -eq 0 ]]; then
    ${SUDO:-} sh -c "$cmd" || { warn "package install failed — run manually:"; note "$cmd"; return 1; }
  else
    warn "no root to install deps — run:"
    note "$cmd"
    return 1
  fi
}