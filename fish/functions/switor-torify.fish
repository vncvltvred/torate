# switor-torify — fish function (rules-aware wrapper).
#
# Runs <cmd> through Tor (torsocks) or direct (env -u LD_PRELOAD) based on the
# target host and the split-tunnel rules in ~/.config/switor/rules.conf:
#   blacklist — listed hosts bypass Tor (direct); rest go through Tor.
#   whitelist — only listed hosts go through Tor; rest go direct.
#
# Target extraction mirrors the bash version: skip flags (-*), prefer a
# URL-shaped arg (scheme:// or user@host), else the first bare token; then
# normalize to a bare host.

function switor-torify --description 'run a command through Tor or direct per split-tunnel rules'
    set -l rules_file "$HOME/.config/switor/rules.conf"
    if set -q SWITOR_RULES
        set rules_file "$SWITOR_RULES"
    end

    set -l cmd ''
    if count $argv >/dev/null
        set cmd $argv[1]
    end
    if test -z "$cmd"
        echo 'usage: switor-torify <cmd> [args...]' >&2
        return 2
    end
    set -l rest $argv[2..-1]

    # Extract the target host from the command args.
    set -l target ''
    for a in $rest
        if string match -q -- '-*' $a
            continue                                    # skip flags
        else if string match -q -r '://|@' -- $a
            set target $a; break                        # URL / user@host wins
        else if test -z "$target"
            set target $a                               # first bare token
        end
    end
    # Normalize: strip scheme, userinfo, /path, :port.
    set target (string replace -r '^[^/]+://' '' -- "$target")
    set target (string replace -r '^[^@]*@' '' -- "$target")
    set target (string replace -r '/.*$' '' -- "$target")
    set target (string replace -r ':[0-9]*$' '' -- "$target")

    # Rules decision (mirrors switor-_goes_via_tor).
    set -l goes_via_tor 0
    if test -f "$rules_file"
        set -l mode (grep -vE '^[[:space:]]*(#|$)' "$rules_file" | grep -m1 -xE 'blacklist|whitelist')
        if test -z "$mode"
            set mode blacklist
        end
        set -l listed 0
        if grep -vE '^[[:space:]]*(#|$)' "$rules_file" | grep -vxE 'blacklist|whitelist' | grep -qxF -- "$target"
            set listed 1
        end
        if test "$mode" = whitelist
            if test $listed -eq 1
                set goes_via_tor 1
            end
        else
            if test $listed -eq 0
                set goes_via_tor 1
            end
        end
    end

    if test -n "$target"; and test $goes_via_tor -eq 1
        command torsocks $cmd $rest                     # through Tor
    else
        # Direct. Drop LD_PRELOAD so libtorsocks can't re-intercept in a
        # torified shell (env -u clears it for this command only).
        command env -u LD_PRELOAD $cmd $rest
    end
end