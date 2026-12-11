# switor

Switchable Tor proxy for **torsocks** with **split tunneling**, **speed-tuned
circuits**, and **throughput auto-throttling** — managed from one CLI in
**bash** or **fish**.

`switor on` torifies your shell (LD_PRELOAD → libtorsocks) so ordinary
commands route through Tor. `switor off` un-torifies it. A rules list +
mode decides, per host, whether a command goes through Tor or direct. And
because Tor circuits vary in speed, `on` probes your circuit's real throughput
and rotates (NEWNYM) until it beats a threshold — so the shell you land in is
already on a fast path.

```
switor on                     # torify + auto probe/rotate if throttled
switor check                  # confirm IsTor
switor status                 # tor + shell + mode + circuit state
switor throttle               # hunt for a faster circuit (explicit)
switor rules add HOST         # split-tunnel: bypass HOST
switor off                    # back to normal
```

**Install** (one command, any distro/init — see [Install](#install)):

```sh
curl -fsSL https://git.vncvltv.red/vncvltvred/switor/raw/branch/main/bootstrap.sh | bash
```

## Why two sets of files (bash **and** fish)

`switor on/off` sets `LD_PRELOAD`, which only sticks if it runs in your
**current** shell. The script on `PATH` runs as a *child* process, so its export
dies when the child exits. So `on/off` must be a **shell function**, not just a
binary:

| shell  | on/off function                                | rules-aware wrapper                    |
|--------|------------------------------------------------|----------------------------------------|
| bash   | `~/.config/switor/hook.bash` (generated)   | `switor-torify` (PATH + hook fn)   |
| fish   | `~/.config/fish/functions/switor.fish`     | `switor-torify.fish`               |

The `switor` binary on `PATH` is the real implementation for everything
*except* `on/off/hook` (which the function shadows and delegates back via
`command switor`). Fish never sources the bash hook, hence the separate
`.fish` function. **Both are shipped and installed** so the repo is portable.

## Install

Requires `tor`, `torsocks`, `curl`, `python3`. Cross-distro (Fedora/RHEL,
Debian/Ubuntu, Arch, openSUSE, Alpine, Void, Gentoo) and cross-init (systemd,
OpenRC, runit, s6, SysV). Built/tested on Fedora 44, tor 0.4.9.x, torsocks
2.4.0, fish 4.9.x.

### One command (recommended)

The shortest path — fetch `bootstrap.sh` and pipe it to bash. It detects the
platform, auto-resolves dependencies with the right package manager, pulls the
rest of the repo, and provisions everything (asks for sudo for the system bits):

```sh
curl -fsSL https://git.vncvltv.red/vncvltvred/switor/raw/branch/main/bootstrap.sh | bash
```

Pinned to a tag/branch or a mirror with env vars:

```sh
curl -fsSL https://git.vncvltv.red/vncvltvred/switor/raw/branch/main/bootstrap.sh \
  | SWITOR_REF=v1.0.0 bash
```

Or run `bootstrap.sh` directly from a clone / downloaded tree (same behaviour,
no pipe):

```sh
./bootstrap.sh                 # detect + resolve deps + install (asks for sudo)
./bootstrap.sh --dry-run       # show the plan (packages + units), install nothing
./bootstrap.sh --no-deps       # skip dependency install (assume present)
./bootstrap.sh --install-fish  # also install fish if missing
./bootstrap.sh --no-sudo       # user parts only
```

### Manual (deps already present)

```sh
./install.sh                   # user parts: scripts, fish funcs, hook, rules seed
sudo ./install.sh              # + system: torrc.d/socks.conf, enable tor,
                               #   torsocks pin, nounset patch (any init)
./install.sh --no-sudo         # force user parts only
./install.sh --no-deps         # skip the dependency check
```

`install.sh` is idempotent — safe to re-run after edits. System pieces needing
root are skipped (with a notice) when unprivileged and picked up on a later
sudo run.

## Layout

```
switor/
├── bootstrap.sh                  # one-shot: detect + resolve deps + install
├── install.sh                    # provisions everything (idempotent)
├── flake.nix                     # Nix flake: package + NixOS module + devShell
├── lib/                          # sourced by bootstrap.sh / install.sh
│   ├── common.sh                 # log/note/warn/die helpers
│   ├── detect.sh                 # distro family, package manager, init system
│   ├── deps.sh                   # per-distro dependency resolution
│   └── init-units.sh             # enable/start tor across systemd/openrc/runit/s6/sv
├── bin/
│   ├── switor                    # main CLI (the real implementation)
│   └── switor-torify             # rules-aware wrapper (PATH fallback)
├── fish/functions/
│   ├── switor.fish               # fish on/off (shadows the binary)
│   └── switor-torify.fish        # fish rules-aware wrapper
├── etc/tor/
│   ├── torrc.d/socks.conf        # speed-tuned tor drop-in
│   └── torsocks.d/99-proxy.conf  # torsocks endpoint (only if none present)
├── patches/
│   └── torsocks-nounset.patch    # nounset fix for /usr/bin/torsocks
└── test/
    └── smoke.sh                  # end-to-end verification
```

## Commands

| command | what it does |
|---|---|
| `switor on` | torify shell; **probe + rotate if throttled** (skip: `on no-throttle`) |
| `switor off` | un-torify |
| `switor status` | tor service, SOCKS, shell state, mode, rules, public IP |
| `switor check [URL]` | verify IsTor via check.torproject.org (routes via SOCKS) |
| `switor newnym` | rotate identity (fresh circuit + exit) |
| `switor throttle [BPS] [N]` | probe throughput; NEWNYM until > BPS or N tries |
| `switor mode [blacklist\|whitelist]` | show or set split-tunnel mode |
| `switor rules add/del/list HOST` | manage the split-tunnel list |
| `switor proxy-on/off` | export http(s)_proxy + no_proxy for proxy-aware apps |
| `switor hook` | (re)generate `hook.bash` + wire `.bashrc` |
| `switor install` | sudo: drop configs, enable+start tor |

## Split tunneling

One rules list + one mode, consumed by **both** the shell wrapper and the proxy
layer. Mode is identified **by value** (`blacklist`/`whitelist`), not by line
position, so a garbled first line can't eat a host.

- **`blacklist`** (default) — everything goes through Tor; listed hosts **bypass**
  it (direct). "Bypass list" semantics.
- **`whitelist`** — everything goes direct; only listed hosts go through Tor.

`switor-torify <cmd>` extracts the target host from the command's args
(skipping flags, preferring a URL-shaped arg), normalizes it, and wraps it with
`torsocks` (Tor) or `env -u LD_PRELOAD` (direct) per the rules.

## Throughput throttling

Tor biases path selection toward `Fast`/high-bandwidth relays, but a single
circuit can still land slow. `throttle` measures real throughput (best-of-N
samples of a fixed-size Cloudflare download through SOCKS) and rotates with
NEWNYM until a sample beats the threshold.

```sh
switor throttle                 # default 2 MB/s, up to 3 rotations
switor throttle 5000000 5       # ≥5 MB/s, up to 5 rotations
```

`switor on` runs a **quiet** version (`throttle-on`) before torifying:
silent when the circuit is already good, speaks only when it rotates or stays
slow, up to 2 rotations. Opt out with `switor on no-throttle` or
`SWITOR_NO_THROTTLE=1`.

### Env overrides

| var | default | meaning |
|---|---|---|
| `SWITOR_SPEED_URL` | Cloudflare 10 MB | probe download target |
| `SWITOR_SPEED_BYTES` | `10000000` | probe file size |
| `SWITOR_THRESHOLD` | `2000000` | default threshold (B/s) |
| `SWITOR_MAXROTATE` | `3` | default max rotations (`throttle`) |
| `SWITOR_TIMEOUT` | `40` | per-fetch curl cap (s) |
| `SWITOR_ON_THRESHOLD` | = THRESHOLD | threshold for the `on` probe |
| `SWITOR_ON_MAXROTATE` | `2` | max rotations for the `on` probe |
| `SWITOR_NO_THROTTLE` | `0` | `1` = skip the `on` probe |

## Distro packaging & dependency auto-resolve

`lib/detect.sh` reads `/etc/os-release` + `ID_LIKE` and probes for each package
manager to classify the host into a **family** and pick the right **PM**.
`lib/deps.sh` maps the required tools (tor, torsocks, curl, python3, optional
fish) to per-family package names and installs whatever's missing.

| family | PM | tor | torsocks | curl | python3 |
|---|---|---|---|---|---|
| fedora/rhel | `dnf`/`yum` | `tor` | `torsocks` | `curl` | `python3` |
| debian/ubuntu | `apt` | `tor` | `socks5-torsocks` → `torsocks` | `curl` | `python3` |
| arch | `pacman` | `tor` | `torsocks` | `curl` | `python` |
| suse | `zypper` | `tor` | `torsocks` | `curl` | `python3` |
| alpine | `apk` | `tor` | `torsocks` (community) | `curl` | `python3` |
| void | `xbps` | `tor` | `torsocks` | `curl` | `python3` |
| gentoo | `emerge` | `net-vpn/tor` | `net-vpn/torsocks` | `net-misc/curl` | `dev-lang/python` |

`ts_deps_plan` fills the `MISSING[]` array; `ts_deps_install [print|install]`
either prints the command (audit) or runs it through the detected PM. Debian
refreshes `apt-get update` if the lists look stale; Alpine notes the community
repo for torsocks. `bootstrap.sh` runs this before provisioning; `install.sh`
re-checks as a safety net (and degrades gracefully without root).

## Init systems

`lib/init-units.sh` abstracts "enable + start tor" and "is SOCKS up" across
five init systems, so the same `install.sh` works everywhere:

| init | detect | enable + start |
|---|---|---|
| **systemd** | `/run/systemd/system` | `systemctl enable --now tor` |
| **OpenRC** | `rc-service` + `/etc/init.d/tor` | `rc-update add tor default; rc-service tor start` |
| **runit** | `sv` + `/etc/sv/tor` | symlink `/etc/sv/tor` → `/etc/service/tor`; `sv up tor` |
| **s6** | `s6-svc`/`s6-rc` | `s6-rc -u change tor` (or `s6-svc -u` on the scan dir) |
| **SysV / none** | `/etc/init.d/tor` or `service` | `/etc/init.d/tor start` \| `service tor start` |

`ts_svc_wait_socks` then polls `127.0.0.1:9050` for up to N seconds so the
installer can confirm the proxy actually came up. All paths are idempotent.

## Nix flake

`flake.nix` packages switor the Nix way:

- **`packages.default`** — installs `switor` + `switor-torify` (wrapped so
  tor/torsocks/curl/python3 resolve in the store), the fish functions into
  `vendor_functions.d` (auto-loaded), and the tor drop-in configs.
- **`nixosModules.default`** — `services.switor.enable`: turns on the `tor`
  service with the speed-tuned settings, writes the torsocks endpoint pin, and
  bakes the **nounset patch** into a `torsocks` override so you don't patch
  `/usr/bin/torsocks` by hand.

```nix
# flake.nix (consumer)
{
  inputs.switor.url = "github:fedonra/switor";
  outputs = { self, nixpkgs, switor, ... }: {
    nixosConfigurations.host = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [ switor.nixosModules.default {
        services.switor.enable = true;
        services.switor.socksPort = 9050;
      } ];
    };
  };
}
```

Or just build the CLI on any Nix system:

```sh
nix build github:fedonra/switor            # -> result/bin/switor
nix run  github:fedonra/switor             # run it directly
nix develop github:fedonra/switor          # devShell: tor, torsocks, fish, shellcheck
```

`nix flake check` runs a syntax check over the CLI, wrapper, `install.sh` and
`bootstrap.sh`.

## The traps (why the code looks like this)

These bit during development and are load-bearing — don't "simplify" them away:

1. **`on/off` must be a shell function.** The binary child's `LD_PRELOAD` export
   dies with the child. Hence `hook.bash` (bash) + `switor.fish` (fish).
2. **The probe curl must run un-torified.** It dials `127.0.0.1:9050` directly;
   in a torified shell torsocks rejects that local-address connect and reports
   `speed=0, http=000`. Fix: `_throttle_measure` wraps curl in
   `env -u LD_PRELOAD -u TORSOCKS_ISOLATE_PID`.
3. **`throttle-on` must run BEFORE `LD_PRELOAD` is set.** A `switor` process
   under `LD_PRELOAD=libtorsocks` swallows the whole probe's stdout (silent,
   exit 0). So `on` calls `throttle-on` before `. /usr/bin/torsocks on` /
   `set -gx LD_PRELOAD`. (Don't try `env -u LD_PRELOAD command switor …` —
   `command` is a fish *builtin*, `env` can't exec it.)
4. **torsocks nounset bug.** `set_ld_preload` does `case "$LD_PRELOAD"` which
   aborts under `set -u` when unset. Patched to `${LD_PRELOAD-}` (4 sites; see
   `patches/torsocks-nounset.patch`).
5. **Control-port cookie is raw 32 bytes.** Auth is `AUTHENTICATE <64-hex>` on
   the *same* line; read it with `open(...).read().strip().hex()`, not a piped
   `xxd` (a stray newline → `515 wrong length`).
6. **`hook.bash` is auto-generated.** After editing the hook's `on)` case in the
   script, regenerate with `switor hook` — the on-disk copy goes stale.
7. **NEWNYM needs a warm-up.** After rotation, `sleep 2` before sampling so the
   new circuit builds on first use.

## Speed notes

- Circuits stay warm: `MaxClientCircuitsPending 3` + `KeepalivePeriod 5 minutes`
  in `torrc.d/socks.conf` (saves 1–3 s of rebuild on the next request).
- `TORSOCKS_ISOLATE_PID=1` builds one circuit per process in parallel instead of
  serializing every stream through one shared path.
- For **CloakBrowser / Chromium** through Tor (LD_PRELOAD doesn't reach a GUI
  browser's own connections): launch with
  `--proxy-server=socks5://127.0.0.1:9050`.

## License

MIT — see [LICENSE](LICENSE).