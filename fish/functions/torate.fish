# torate — fish function wrapper.
#
# `torate on/off` MUST run in the current fish shell (they set/unset
# LD_PRELOAD, which dies with a child process). The bash script on PATH runs
# as a child, so this function shadows it for on/off and delegates everything
# else to the real script via `command torate`.

function torate --description 'switchable Tor proxy (torsocks) — on/off/status/rules'
    # Resolve the torsocks preload path (same as torsocks' SHLIB).
    set -l shlib /usr/lib64/torsocks/libtorsocks.so
    for cand in /usr/lib64/torsocks/libtorsocks.so /usr/lib/torsocks/libtorsocks.so
        if test -e "$cand"
            set shlib "$cand"
            break
        end
    end

    set -l arg0 ''
    if count $argv >/dev/null
        set arg0 $argv[1]
    end

    switch "$arg0"
        case on
            if string match -q '*libtorsocks*' -- $LD_PRELOAD
                echo 'torate: already torified'
                return 0
            end
            if not ss -lnt 2>/dev/null | grep -q ':9050'
                echo 'torate: WARNING tor not up yet (sudo systemctl start tor)'
            end
            # Probe + rotate-if-throttled BEFORE setting LD_PRELOAD, so the
            # probe runs in a clean (un-torified) shell — a torsocks-wrapped
            # `torate` swallows the probe output.  Opt out: `on no-throttle`
            # or TORATE_NO_THROTTLE=1.
            set -l do_throttle 1
            if test (count $argv) -ge 2; and begin
                    test "$argv[2]" = no-throttle
                    or  test "$argv[2]" = notrottle
                end
                set do_throttle 0
            end
            if test $do_throttle -eq 1
                command torate throttle-on
            end
            # Prepend (don't clobber) any existing LD_PRELOAD, like torsocks.
            if set -q LD_PRELOAD; and test -n "$LD_PRELOAD"
                set -gx LD_PRELOAD "$shlib:$LD_PRELOAD"
            else
                set -gx LD_PRELOAD "$shlib"
            end
            set -gx TORSOCKS_ISOLATE_PID 1   # per-process circuit isolation
            command torate hook >/dev/null 2>&1
            echo 'torate: torified. use torate-torify <cmd> for rules-aware wrapping'
            return 0

        case off
            if not string match -q '*libtorsocks*' -- $LD_PRELOAD
                echo 'torate: shell not torified'
                return 0
            end
            # Strip libtorsocks from LD_PRELOAD (preserve anything else).
            # Replace the path (and one adjacent colon) then tidy stray colons.
            set -l rest (string replace -r -- "(^|:)$shlib(:?)" '' "$LD_PRELOAD")
            set rest (string replace -r '^:' '' -- "$rest")
            set rest (string replace -r ':$' '' -- "$rest")
            if test -z "$rest"
                set -e LD_PRELOAD
            else
                set -gx LD_PRELOAD "$rest"
            end
            echo 'torate: tor mode deactivated.'
            return 0
    end

    # Everything else (status, check, newnym, mode, rules, hook, proxy-on/off,
    # install, ...) delegates to the real bash script.
    command torate $argv
end