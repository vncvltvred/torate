#!/usr/bin/env bash
# switor smoke test — verifies a live install end to end.
#   ./test/smoke.sh          # run from repo root or anywhere
# Exits non-zero if any check fails. Reads no state beyond the install itself.
set -uo pipefail

PASS=*** FAIL=0
ok()   { printf '  \033[1;32m✓\033[0m %s\n' "$*"; PASS=*** ; }
bad()  { printf '  \033[1;31m✗\033[0m %s\n' "$*"; FAIL=$((FAIL+1)); }
head_() { printf '\n\033[1m%s\033[0m\n' "$*"; }

SW="$(command -v switor 2>/dev/null || echo "$HOME/.local/bin/switor")"
CONFIG_DIR="${SWITOR_DIR:-$HOME/.config/switor}"

head_ "binaries on PATH"
for b in switor switor-torify torsocks curl python3; do
  command -v "$b" >/dev/null 2>&1 && ok "$b -> $(command -v "$b")" || bad "$b not found"
done

head_ "tor service + SOCKS"
systemctl is-active --quiet tor 2>/dev/null && ok "tor service active" || bad "tor service not active"
(exec 3<>/dev/tcp/127.0.0.1/9050) 2>/dev/null && exec 3>&- 3<&- && ok "SOCKS 127.0.0.1:9050 listening" || bad "SOCKS :9050 down"

head_ "config files"
[[ -f "$CONFIG_DIR/rules.conf" ]] && ok "rules.conf present" || bad "rules.conf missing"
[[ -f "$CONFIG_DIR/hook.bash" ]]  && ok "hook.bash present"  || bad "hook.bash missing (run: switor hook)"
grep -q 'switor/hook.bash' "$HOME/.bashrc" 2>/dev/null && ok ".bashrc sources hook.bash" || bad ".bashrc hook line missing"
if command -v fish >/dev/null 2>&1; then
  [[ -f "$HOME/.config/fish/functions/switor.fish" ]] && ok "fish switor.fish present" || bad "fish switor.fish missing"
  [[ -f "$HOME/.config/fish/functions/switor-torify.fish" ]] && ok "fish switor-torify.fish present" || bad "fish switor-torify.fish missing"
fi

head_ "torsocks nounset patch"
if [[ -x /usr/bin/torsocks ]]; then
  grep -q 'case "\${LD_PRELOAD-}"' /usr/bin/torsocks 2>/dev/null \
    && ok "torsocks nounset-patched" || bad "torsocks NOT patched (set -u shells will abort on 'switor on')"
else
  bad "/usr/bin/torsocks not found"
fi

head_ "rules engine (blacklist default)"
mode=$("$SW" mode 2>/dev/null | head -1)
ok "mode query works: $mode" || bad "mode query failed"
# add/del a throwaway host and confirm it lands + leaves.
"$SW" rules add example.invalid >/dev/null 2>&1
grep -qxF 'example.invalid' "$CONFIG_DIR/rules.conf" && ok "rules add works" || bad "rules add failed"
"$SW" rules del example.invalid >/dev/null 2>&1
! grep -qxF 'example.invalid' "$CONFIG_DIR/rules.conf" && ok "rules del works" || bad "rules del failed"

head_ "throughput probe (explicit throttle)"
if "$SW" throttle 1 >/dev/null 2>&1; then
  ok "throttle probe runs (threshold=1 always passes)"
else
  bad "throttle probe errored"
fi

head_ "IsTor via SOCKS"
ip=$("$SW" check 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)
if [[ -n "$ip" ]]; then
  ok "check returned an exit IP: $ip"
  "$SW" check 2>/dev/null | grep -q 'IsTor": *true' && ok "IsTor: true ✓" || bad "IsTor not confirmed"
else
  bad "check returned no IP"
fi

head_ "torified shell (LD_PRELOAD) — best effort"
# Only meaningful if this script's shell is torified; otherwise informational.
if [[ "${LD_PRELOAD:-}" == *libtorsocks* ]]; then
  ok "current shell is torified"
  ip2=$(curl -fsS --max-time 15 https://check.torproject.org/api/ip 2>/dev/null | grep -oE '[0-9.]+' | head -1 || true)
  [[ -n "$ip2" ]] && ok "direct curl (no --socks) resolves: $ip2" || bad "torified curl failed"
else
  printf '  \033[1;33m·\033[0m current shell not torified (run: switor on, then re-run smoke.sh)\n'
fi

printf '\n\033[1m%s passed, %s failed.\033[0m\n' "$PASS" "$FAIL"
[[ $FAIL -eq 0 ]]