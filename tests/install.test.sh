#!/usr/bin/env bash
# Tests for install.sh: hermetic sandbox, fake HOME, curated PATH with stubs.
# Nothing here touches the real ~/.config, the real cache or the network.
#
#   ./tests/install.test.sh
#
# Exit code: 0 when every case passes, 1 otherwise.
set -uo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." >/dev/null 2>&1 && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fails=0
pass() { printf '  ok   %s\n' "$1"; }
fail() { printf '  FAIL %s\n' "$1"; fails=$((fails + 1)); }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got '$2', want '$3')"; fi; }
yes_() { if [ "$2" -eq 0 ]; then pass "$1"; else fail "$1"; fi; }
no_() { if [ "$2" -ne 0 ]; then pass "$1"; else fail "$1"; fi; }
has_() { if printf '%s' "$2" | grep -qF -- "$3"; then pass "$1"; else fail "$1 (missing '$3')"; fi; }
no_has() { if printf '%s' "$2" | grep -qF -- "$3"; then fail "$1 (unexpected '$3')"; else pass "$1"; fi; }

# ------------------------------------------------------------------ sandbox
# A curated PATH: real coreutils, stubbed externals. Keeps the test independent
# of what this machine happens to have installed.
make_minbin() {
    local dir="$1"
    mkdir -p "$dir"
    local t
    for t in bash jq stat sed grep cp mv mkdir chmod mktemp rm head tail cut tr cat dirname basename \
             sha256sum touch awk find sleep wc sort date xargs env cmp diff ln readlink; do
        path="$(command -v "$t" 2>/dev/null)" || continue
        ln -s "$path" "$dir/$t"
    done
    cat > "$dir/curl" <<'EOF'
#!/bin/sh
# Token validation only: pretend every request succeeds, and log that it was called.
printf 'curl %s\n' "$*" >> "$(dirname "$0")/../curl.log"
printf '{"voices":[]}'
exit 0
EOF
    cat > "$dir/mpv" <<'EOF'
#!/bin/sh
exit 0
EOF
    cat > "$dir/socat" <<'EOF'
#!/bin/sh
exit 1
EOF
    cat > "$dir/wl-paste" <<'EOF'
#!/bin/sh
printf 'hola'
EOF
    cat > "$dir/notify-send" <<'EOF'
#!/bin/sh
exit 0
EOF
    cat > "$dir/hyprctl" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$dir/../hyprctl.log"
case "\$1" in
    reload) [ -e "$dir/../reload-fails" ] && exit 1; : > "$dir/../reloaded" ;;
    configerrors)
        # Errors already there before the run, then the ones this run could introduce: the run
        # reads the first set as its baseline and may only blame the second on itself.
        cat "$dir/../configerrors-before" 2>/dev/null
        [ -e "$dir/../reloaded" ] && cat "$dir/../configerrors" 2>/dev/null
        exit 0 ;;
esac
exit 0
EOF
    cat > "$dir/omarchy" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$dir/../omarchy.log"
case "\$1 \$2" in
    "plugin validate")
        [ -e "$dir/../validate-sleeps" ] && sleep 3
        [ -e "$dir/../validate-fails" ] && exit 1 ;;
esac
exit 0
EOF
    chmod +x "$dir"/curl "$dir"/mpv "$dir"/socat "$dir"/wl-paste \
             "$dir"/notify-send "$dir"/hyprctl "$dir"/omarchy
}

# Minimal PATH with no mpv, to prove the dependency gate aborts before editing anything.
make_minbin_nodep() {
    local dir="$1"
    make_minbin "$dir"
    rm -f "$dir/mpv"
}

new_sandbox() {  # $1 = case name; sets SB
    SB="$WORK/$1"
    mkdir -p "$SB/home/.config/hypr" "$SB/run" "$SB/bin"
    cp -a "$ROOT/clipboard-speech" "$ROOT/install.sh" "$ROOT/config.example.sh" "$SB/"
    mkdir -p "$SB/panel"
    cp -a "$ROOT/panel/." "$SB/panel/"
    printf 'o.bind("ALT + K", "Terminal", "kitty")\n' > "$SB/home/.config/hypr/bindings.lua"
    make_minbin "$SB/bin"
}

run_install() {  # $1 = minbin dir, rest = args. SB_TOKEN goes in the environment, never in argv.
    # Both target paths are pinned to the sandbox: a parent shell that exports either one would
    # otherwise send the run at the real user config, outside the sandbox this suite owns.
    local bin="$1"; shift
    PATH="$bin" HOME="$SB/home" XDG_CACHE_HOME="$SB/home/.cache" XDG_RUNTIME_DIR="$SB/run" \
        HYPR_BINDINGS_FILE="$SB/home/.config/hypr/bindings.lua" \
        OMARCHY_PLUGINS_DIR="$SB/home/.config/omarchy/plugins" \
        SPEECHIFY_TOKEN="${SB_TOKEN:-}" "$SB/install.sh" "$@"
}

bindings() { cat "$SB/home/.config/hypr/bindings.lua"; }
count_bind() { grep -cE "clipboard-speech'? $1[\"']" "$SB/home/.config/hypr/bindings.lua" 2>/dev/null || true; }
count_bind_any() { grep -cE "clipboard-speech'? $1[\"']" "$SB/home/.config/hypr/bindings.lua" 2>/dev/null || true; }
active_bindings() {  # only the lines that are active code: no --[[ ]] block, no -- comment
    awk '
        function code(line,   out, pos, n, found, rest) {
            out = ""; n = length(line); pos = 1
            while (pos <= n) {
                if (inblock) {
                    found = index(substr(line, pos), "]]")
                    if (found == 0) return out
                    pos = pos + found + 1; inblock = 0; continue
                }
                found = index(substr(line, pos), "--")
                if (found == 0) return out substr(line, pos)
                out = out substr(line, pos, found - 1)
                rest = substr(line, pos + found + 1)
                if (substr(rest, 1, 2) == "[[") { inblock = 1; pos = pos + found + 3; continue }
                return out
            }
            return out
        }
        { if (code($0) !~ /[^[:space:]]/) next; print }
    ' "$SB/home/.config/hypr/bindings.lua" 2>/dev/null
}
count_bind_active() { active_bindings | grep -cE "clipboard-speech'? $1[\"']" || true; }
temps_beside_bindings() { find "$SB/home/.config/hypr" -maxdepth 1 -name "$1" | wc -l; }

# ------------------------------------------------------------------ A: dry run
new_sandbox dryrun
before="$(sha256sum "$SB/home/.config/hypr/bindings.lua" | cut -d' ' -f1)"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" --dry-run 2>&1)"; rc=$?
eq   "dry-run exits 0"              "$rc" "0"
has_ "dry-run reports the did-not-write note" "$out" "nothing was written"
if [ -e "$SB/config.sh" ]; then fail "dry-run wrote config.sh"; else pass "dry-run wrote no config.sh"; fi
eq   "dry-run left bindings untouched" "$(sha256sum "$SB/home/.config/hypr/bindings.lua" | cut -d' ' -f1)" "$before"
if [ -e "$SB/home/.config/omarchy/plugins/clipboardspeech-panel" ]; then
    fail "dry-run copied the panel"
else
    pass "dry-run copied no panel"
fi

# ------------------------------------------------------------------ B: real install
new_sandbox install
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
eq   "install exits 0"                   "$rc" "0"
eq   "config.sh is created from example" "$(grep -c 'MIN_CHARS_SUMMARY' "$SB/config.sh" 2>/dev/null || echo 0)" "1"
eq   "config.sh mode 600"                "$(stat -c '%a' "$SB/config.sh")" "600"
eq   ".env.local mode 600"               "$(stat -c '%a' "$SB/.env.local")" "600"
has_ ".env.local holds the token"        "$(cat "$SB/.env.local")" "SPEECHIFY_TOKEN=sk_test"
eq   "one speak bind"                    "$(count_bind speak)" "1"
eq   "one pause bind"                    "$(count_bind pause)" "1"
has_ "speak bind points at this checkout" "$(bindings)" "'$SB/clipboard-speech' speak"
has_ "pause bind points at this checkout" "$(bindings)" "'$SB/clipboard-speech' pause"
if [ -d "$SB/home/.config/omarchy/plugins/clipboardspeech-panel/panel" ]; then
    fail "panel copy nested inside itself"
else
    pass "panel copy has no nested panel/panel"
fi
eq   "manifest scriptPath is absolute" \
     "$(jq -r '.barWidget.defaults.scriptPath' "$SB/home/.config/omarchy/plugins/clipboardspeech-panel/manifest.json" 2>/dev/null)" \
     "$SB/clipboard-speech"
eq   "manifest schema default matches" \
     "$(jq -r '.barWidget.schema[] | select(.key=="scriptPath") | .defaultValue' "$SB/home/.config/omarchy/plugins/clipboardspeech-panel/manifest.json" 2>/dev/null)" \
     "$SB/clipboard-speech"
if [ -f "$SB/panel/manifest.json" ]; then
    eq   "source manifest left untouched" \
         "$(jq -r '.barWidget.defaults.scriptPath' "$SB/panel/manifest.json")" ""
fi
has_ "plugin enabled in the tray section" "$(cat "$SB/omarchy.log")" "plugin enable clipboardspeech.panel --section tray"
has_ "shell restarted"                    "$(cat "$SB/omarchy.log")" "restart shell"
has_ "hyprland reloaded"                  "$(cat "$SB/hyprctl.log")" "reload"

# ------------------------------------------------------------------ C: idempotency
printf '\n# marker: do not lose me\n' >> "$SB/config.sh"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
eq   "second run exits 0"        "$rc" "0"
eq   "speak bind not duplicated" "$(count_bind speak)" "1"
eq   "pause bind not duplicated" "$(count_bind pause)" "1"
has_ "existing config.sh preserved" "$(cat "$SB/config.sh")" "# marker: do not lose me"
eq   "bindings line count stable" "$(wc -l < "$SB/home/.config/hypr/bindings.lua")" "3"
eq   "manifest still correct" \
     "$(jq -r '.barWidget.defaults.scriptPath' "$SB/home/.config/omarchy/plugins/clipboardspeech-panel/manifest.json")" \
     "$SB/clipboard-speech"

# ------------------------------------------------------------------ D: missing dependency
new_sandbox nodep
rm -f "$SB/bin/mpv"
before="$(sha256sum "$SB/home/.config/hypr/bindings.lua" | cut -d' ' -f1)"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
no_  "missing dependency aborts"        "$rc"
has_ "missing dependency names pacman"  "$out" "sudo pacman -S"
eq   "missing dependency touched nothing" "$(sha256sum "$SB/home/.config/hypr/bindings.lua" | cut -d' ' -f1)" "$before"
if [ -e "$SB/config.sh" ]; then fail "missing dependency wrote config.sh"; else pass "missing dependency wrote no config.sh"; fi

# ------------------------------------------------------------------ E: no bindings file
new_sandbox nobinds
rm -f "$SB/home/.config/hypr/bindings.lua"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
eq   "install without bindings file still succeeds" "$rc" "0"
if [ -e "$SB/home/.config/hypr/bindings.lua" ]; then
    fail "install invented a bindings file"
else
    pass "install did not invent a bindings file"
fi
has_ "install prints the lines to add" "$out" "o.bind("

# ------------------------------------------------------------------ F: skip panel and keys
new_sandbox skip
before="$(sha256sum "$SB/home/.config/hypr/bindings.lua" | cut -d' ' -f1)"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" --no-keys --no-panel 2>&1)"; rc=$?
eq   "--no-keys --no-panel exits 0"          "$rc" "0"
eq   "--no-keys left bindings untouched"     "$(sha256sum "$SB/home/.config/hypr/bindings.lua" | cut -d' ' -f1)" "$before"
if [ -e "$SB/home/.config/omarchy/plugins/clipboardspeech-panel" ]; then
    fail "--no-panel copied the panel"
else
    pass "--no-panel copied nothing"
fi

# ------------------------------------------------------------------ G: token on stdin
new_sandbox stdin
out="$(printf 'sk_stdin\n' | run_install "$SB/bin" --no-keys --no-panel 2>&1)"; rc=$?
eq   "token on stdin exits 0"          "$rc" "0"
has_ "token on stdin was saved"        "$(cat "$SB/.env.local" 2>/dev/null)" "SPEECHIFY_TOKEN=sk_stdin"

# ------------------------------------------------------------------ H: token already configured
new_sandbox existing
printf 'SPEECHIFY_TOKEN=sk_existing\n' > "$SB/config.sh"
chmod 600 "$SB/config.sh"
out="$(run_install "$SB/bin" --no-keys --no-panel 2>&1)"; rc=$?
eq   "existing token exits 0"          "$rc" "0"
has_ "existing token is reported"      "$out" "token already configured"
if [ -e "$SB/.env.local" ]; then fail "existing token was rewritten to .env.local"; else pass "existing token not duplicated"; fi
if [ -e "$SB/curl.log" ]; then fail "existing token was revalidated over the network"; else pass "existing token not revalidated"; fi
has_ "existing config.sh preserved"    "$(cat "$SB/config.sh")" "SPEECHIFY_TOKEN=sk_existing"

# ------------------------------------------------------------------ I: rollback on config errors
new_sandbox rollback
printf 'err: bindings.lua:3: bad symbol\n' > "$SB/configerrors"
before="$(sha256sum "$SB/home/.config/hypr/bindings.lua" | cut -d' ' -f1)"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
no_  "config errors abort the run"     "$rc"
has_ "config errors are reported"     "$out" "restored to its previous content"
eq   "bindings restored byte for byte" "$(sha256sum "$SB/home/.config/hypr/bindings.lua" | cut -d' ' -f1)" "$before"
eq   "no bind left behind"            "$(count_bind speak)" "0"
# The baseline was empty: this error is the one the run introduced, so it must still roll back.
if [ -e "$SB/configerrors-before" ]; then
    fail "the introduced-error case had a baseline"
else
    pass "the introduced-error case starts from an empty baseline"
fi
eq   "the error appeared only after the reload" "$( [ -e "$SB/reloaded" ] && echo yes || echo no )" "yes"
if [ -e "$SB/home/.config/hypr/bindings.lua.clipboard-speech.bak" ]; then
    fail "backup file left behind"
else
    pass "no backup file left behind"
fi

# ------------------------------------------------------------------ J: no trailing newline
new_sandbox nonl
printf 'o.bind("ALT + K", "Terminal", "kitty")' > "$SB/home/.config/hypr/bindings.lua"
SB_TOKEN=sk_test run_install "$SB/bin" >/dev/null 2>&1
tmpfile="$WORK/nonl.out"; bindings > "$tmpfile"
eq   "no glued bind line"            "$(grep -c 'kitty")o\.bind' "$tmpfile")" "0"
eq   "three lines after appending"   "$(wc -l < "$tmpfile")" "3"

# ------------------------------------------------------------------ K: path with spaces
new_sandbox spaced
spaced="$WORK/with space"
cp -a "$SB" "$spaced"
SB="$spaced"
SB_TOKEN=sk_test run_install "$SB/bin" >/dev/null 2>&1
has_ "bind path keeps spaces"        "$(bindings)" "'$SB/clipboard-speech' speak"
eq   "manifest path keeps spaces"    "$(jq -r '.barWidget.defaults.scriptPath' "$SB/home/.config/omarchy/plugins/clipboardspeech-panel/manifest.json")" "$SB/clipboard-speech"

# ------------------------------------------------------------------ L: stale panel file
new_sandbox stale
mkdir -p "$SB/home/.config/omarchy/plugins/clipboardspeech-panel"
printf 'x\n' > "$SB/home/.config/omarchy/plugins/clipboardspeech-panel/STALE.md"
SB_TOKEN=sk_test run_install "$SB/bin" >/dev/null 2>&1
if [ -e "$SB/home/.config/omarchy/plugins/clipboardspeech-panel/STALE.md" ]; then
    fail "stale panel file survived"
else
    pass "panel directory replaced, not merged"
fi
if ls -d "$SB/home/.config/omarchy/plugins"/.clipboardspeech-* >/dev/null 2>&1; then
    fail "temporary panel directory left behind"
else
    pass "no temporary panel directory left behind"
fi

# ------------------------------------------------------------------ M: stale bind from another checkout
new_sandbox stalebind
printf 'o.bind("ALT + X", "Speak clipboard", "/old/checkout/clipboard-speech speak")\n' \
    > "$SB/home/.config/hypr/bindings.lua"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
eq   "stale bind install exits 0"          "$rc" "0"
has_ "stale bind is repointed"              "$(bindings)" "'$SB/clipboard-speech' speak"
has_ "repointing is reported"               "$out" "repointed speak"
eq   "stale bind chord is preserved"      "$(grep -c 'o.bind("ALT + X"' "$SB/home/.config/hypr/bindings.lua")" "1"
eq   "stale bind not duplicated"           "$(count_bind speak)" "1"

# ------------------------------------------------------------------ N: dry-run writes nothing
new_sandbox drytree
tree_hash() { find "$SB/home" "$SB/panel" "$SB/config.sh" "$SB/.env.local" -type f 2>/dev/null \
    | sort | xargs sha256sum | sha256sum; }
h="$(tree_hash)"
SB_TOKEN=sk_test run_install "$SB/bin" --dry-run >/dev/null 2>&1
eq "dry-run leaves the tree identical" "$(tree_hash)" "$h"

# ------------------------------------------------------------------ O: rejected token
new_sandbox badtoken
printf '#!/bin/sh\nexit 22\n' > "$SB/bin/curl"; chmod +x "$SB/bin/curl"
out="$(SB_TOKEN=sk_bad run_install "$SB/bin" --no-keys --no-panel 2>&1)"; rc=$?
eq   "rejected token still exits 0"      "$rc" "0"
has_ "rejected token is reported"          "$out" "did not validate"
has_ "rejected token stays pending"        "$out" "set-token"

# ------------------------------------------------------------------ P: duplicated stale binds
new_sandbox dupbind
printf 'o.bind("ALT + X", "Speak clipboard", "/old/checkout/clipboard-speech speak")\n%.0s' 1 2 \
    > "$SB/home/.config/hypr/bindings.lua"
SB_TOKEN=sk_test run_install "$SB/bin" >/dev/null 2>&1
tmpfile="$WORK/dupbind.out"; bindings > "$tmpfile"
eq   "both duplicated stale binds repointed" "$(grep -cF "'$SB/clipboard-speech' speak" "$tmpfile")" "2"
eq   "no stale path left behind"             "$(grep -cF '/old/checkout' "$tmpfile")" "0"
eq   "chord preserved on both"                "$(grep -cF 'o.bind("ALT + X", "Speak clipboard"' "$tmpfile")" "2"

# ------------------------------------------------------------------ Q: symlinked bindings file
# stow/chezmoi keep one real file and link to it: the installer must edit through the link, not
# replace it with a copy.
new_sandbox symlink
real="$SB/home/.config/hypr/dotfiles.binds.lua"
mv "$SB/home/.config/hypr/bindings.lua" "$real"
ln -s dotfiles.binds.lua "$SB/home/.config/hypr/bindings.lua"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
eq   "symlinked bindings install exits 0"  "$rc" "0"
if [ -L "$SB/home/.config/hypr/bindings.lua" ]; then
    pass "bindings.lua stays a symlink"
else
    fail "bindings.lua was replaced by a regular file"
fi
has_ "the symlink target got the speak bind" "$(cat "$real")" "'$SB/clipboard-speech' speak"
has_ "the symlink target got the pause bind" "$(cat "$real")" "'$SB/clipboard-speech' pause"
eq   "no temp file next to the symlink target" "$(temps_beside_bindings '.clipboard-speech.*')" "0"

# ------------------------------------------------------------------ R: single-quoted stale bind
# Lua accepts both quote styles; a single-quoted bind must be repointed, never duplicated.
new_sandbox singlequote
printf '%s\n' "o.bind('ALT + X', 'Speak clipboard', '/old/x/clipboard-speech speak')" \
    > "$SB/home/.config/hypr/bindings.lua"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
eq   "single-quoted bind install exits 0" "$rc" "0"
eq   "single-quoted bind is not duplicated" "$(count_bind_any speak)" "1"
has_ "single-quoted bind is repointed"    "$(bindings)" "'$SB/clipboard-speech' speak"
eq   "no stale single-quoted path"        "$(grep -cF '/old/x' "$SB/home/.config/hypr/bindings.lua")" "0"
eq   "single-quoted chord preserved"      "$(grep -cF 'ALT + X' "$SB/home/.config/hypr/bindings.lua")" "1"

# ------------------------------------------------------------------ S: duplicated binds warn
# Two binds for one action are the user's lines: report them, do not delete them.
new_sandbox dupwarn
printf 'o.bind("ALT + X", "Speak clipboard", "%s speak")\no.bind("ALT + P", "Speak clipboard", "%s speak")\n' \
    "$SB/clipboard-speech" "$SB/clipboard-speech" > "$SB/home/.config/hypr/bindings.lua"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
eq   "duplicated binds install exits 0"     "$rc" "0"
has_ "duplicated binds are reported"        "$out" "speak is bound 2 times"
has_ "duplicated bind hint is actionable"   "$out" "remove the extra line by hand"
eq   "duplicated binds are not removed"     "$(count_bind speak)" "2"

# ------------------------------------------------------------------ T: line containing a backslash
# awk -v reprocessed escapes, so this line never matched while the script claimed success.
new_sandbox backslash
printf '%s\n' 'o.bind("ALT + X", "Speak clipboard", "C:\old\checkout\clipboard-speech speak")' \
    > "$SB/home/.config/hypr/bindings.lua"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
eq   "backslash bind install exits 0"   "$rc" "0"
has_ "backslash bind is repointed"      "$(bindings)" "'$SB/clipboard-speech' speak"
eq   "backslash path gone"               "$(grep -cF 'C:\old' "$SB/home/.config/hypr/bindings.lua")" "0"
has_ "backslash repoint is reported"    "$out" "repointed speak"
eq   "one bind after the backslash repoint" "$(count_bind_any speak)" "1"

# ------------------------------------------------------------------ U: aborted run leaves no temp
new_sandbox aborttemp
printf 'err: bindings.lua:3: bad symbol\n' > "$SB/configerrors"
SB_TOKEN=sk_test run_install "$SB/bin" >/dev/null 2>&1; rc=$?
no_  "configerrors abort exits non-zero"            "$rc"
eq   "no .clipboard-speech temp file after the abort" "$(temps_beside_bindings '.clipboard-speech.*')" "0"
eq   "no .next file after the abort"                   "$(temps_beside_bindings '*.next')" "0"
eq   "abort left no bind behind"                       "$(count_bind speak)" "0"

# ------------------------------------------------------------------ V: successful run leaves no temp
new_sandbox cleantemp
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
eq   "clean run exits 0"                               "$rc" "0"
eq   "no .clipboard-speech temp file after success"     "$(temps_beside_bindings '.clipboard-speech.*')" "0"
eq   "no .next file after success"                      "$(temps_beside_bindings '*.next')" "0"
eq   "both binds written"                               "$(count_bind speak)$(count_bind pause)" "11"

# ------------------------------------------------------------------ W: dry run leaves no temp
new_sandbox drytemp
SB_TOKEN=sk_test run_install "$SB/bin" --dry-run >/dev/null 2>&1
if [ -e "$SB/home/.config/hypr/bindings.lua" ]; then
    eq "dry-run created no temp file next to bindings" "$(temps_beside_bindings '.clipboard-speech.*')" "0"
else
    fail "dry-run removed the bindings file"
fi

# ------------------------------------------------------------------ X: --token is gone
# The token never travels in argv: the process command line is visible in ps and kept in history.
new_sandbox tokenflag
out="$(run_install "$SB/bin" --token sk_argv 2>&1)"; rc=$?
eq   "--token is rejected"                   "$rc" "2"
has_ "--token rejection names the flag"      "$out" "--token"
out="$(run_install "$SB/bin" --token=sk_argv 2>&1)"; rc=$?
eq   "--token= is rejected too"               "$rc" "2"
if [ -e "$SB/.env.local" ]; then fail "--token wrote a token file"; else pass "--token wrote no token"; fi

# ------------------------------------------------------------------ Y: a value-taking option needs its value
new_sandbox optionvalue
out="$(SB_TOKEN=sk_test run_install "$SB/bin" --section --no-restart 2>&1)"; rc=$?
eq   "--section followed by a flag exits 2"   "$rc" "2"
has_ "the message names --section"           "$out" "--section needs a value"
no_has "no shell restart happened"           "$(cat "$SB/omarchy.log" 2>/dev/null)" "restart shell"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" --section 2>&1)"; rc=$?
eq   "--section without an argument exits 2"  "$rc" "2"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" --section= 2>&1)"; rc=$?
eq   "--section= (empty value) exits 2"       "$rc" "2"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" --section bar 2>&1)"; rc=$?
eq   "--section bar still installs"            "$rc" "0"
has_ "--section bar is passed on"            "$(cat "$SB/omarchy.log")" "--section bar"

# ------------------------------------------------------------------ Z: a commented bind is not a bind
# A commented line pointing at this checkout must not hide a missing bind, nor be repointed.
new_sandbox commentbind
printf '%s\n' '-- o.bind("ALT + X", "Speak clipboard", "/old/checkout/clipboard-speech speak")' \
    > "$SB/home/.config/hypr/bindings.lua"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
eq   "commented bind install exits 0"         "$rc" "0"
eq   "the commented line is untouched"       "$(sed -n 1p "$SB/home/.config/hypr/bindings.lua")" \
     '-- o.bind("ALT + X", "Speak clipboard", "/old/checkout/clipboard-speech speak")'
no_has "a comment is not reported as bound"  "$out" "already bound"
eq   "one active speak bind was appended"     "$(count_bind_active speak)" "1"
eq   "one active pause bind was appended"     "$(count_bind_active pause)" "1"

# ------------------------------------------------------------------ AA: a checkout path holding a double quote
# $CLI sits inside a Lua string: an unescaped `"` would end it early and inject Lua.
new_sandbox quotepath
quoted="$WORK/quote\"dir"
cp -a "$SB" "$quoted" && SB="$quoted"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
eq   "quoted-path install exits 0"           "$rc" "0"
has_ "the quote is escaped in the bind"      "$(bindings)" "quote\\\"dir/clipboard-speech' speak"
eq   "the raw quote is not emitted"           "$(grep -cF 'quote"dir/clipboard-speech speak' "$SB/home/.config/hypr/bindings.lua")" "0"
eq   "every bind line keeps its quotes balanced" \
     "$(awk '{ n = 0; for (i = 1; i <= length($0); i++) { c = substr($0, i, 1)
                if (c == "\\") { i++; continue }
                if (c == "\"") n++ }
              if (n % 2) print NR }' "$SB/home/.config/hypr/bindings.lua" | wc -l)" "0"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
eq   "second quoted-path run exits 0"         "$rc" "0"
eq   "the escaped bind is not duplicated"     "$(count_bind speak)" "1"
has_ "the escaped bind is reported bound"    "$out" "already bound"

# ------------------------------------------------------------------ AB: a panel that does not validate
# The old panel is the only working one: it comes back before the shell is restarted.
new_sandbox badpanel
mkdir -p "$SB/home/.config/omarchy/plugins/clipboardspeech-panel"
printf 'x\n' > "$SB/home/.config/omarchy/plugins/clipboardspeech-panel/PREVIOUS.md"
touch "$SB/validate-fails"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
eq   "failed panel validation exits 0"        "$rc" "0"
has_ "failed panel validation is reported"   "$out" "validate failed"
eq   "the previous panel is back in place"    "$(cat "$SB/home/.config/omarchy/plugins/clipboardspeech-panel/PREVIOUS.md" 2>/dev/null)" "x"
if [ -e "$SB/home/.config/omarchy/plugins/clipboardspeech-panel/Panel.qml" ]; then
    fail "the refused panel was left in place"
else
    pass "the refused panel was taken back out"
fi
no_has "the refused panel was not enabled"   "$(cat "$SB/omarchy.log" 2>/dev/null)" "plugin enable"
no_has "the shell was not restarted"         "$(cat "$SB/omarchy.log" 2>/dev/null)" "restart shell"
if ls -d "$SB/home/.config/omarchy/plugins"/.clipboardspeech-* >/dev/null 2>&1; then
    fail "panel backup left behind"
else
    pass "no panel backup left behind"
fi

# ------------------------------------------------------------------ AC: a reload Hyprland never saw
# TTY, SSH or no compositor: the exit status is not success just because the command ran.
new_sandbox reloadfail
touch "$SB/reload-fails"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
eq   "failed reload still exits 0"           "$rc" "0"
has_ "failed reload warns"                   "$out" "hyprctl reload failed"
no_has "failed reload never claims success"  "$out" "reloaded without config errors"
has_ "failed reload stays pending"           "$out" "reload Hyprland from a Hyprland session"
eq   "failed reload still wrote the bind"     "$(count_bind speak)" "1"

# ------------------------------------------------------------------ AD: an unknown argument is never echoed
# `--token=sk_live_...` is what someone still types after the flag was removed: the value is a
# secret, so the message names the flag and never the part after `=`.
new_sandbox unknownecho
out="$(run_install "$SB/bin" --token=sk_secret_value 2>&1)"; rc=$?
eq   "unknown argument exits 2"                     "$rc" "2"
has_ "unknown argument names the flag"              "$out" "unknown argument: --token"
no_has "unknown argument never echoes the value"    "$out" "sk_secret_value"
out="$(run_install "$SB/bin" leftovers 2>&1)"; rc=$?
eq   "a positional argument exits 2"                 "$rc" "2"
has_ "a positional argument is labelled, not quoted" "$out" "unknown argument: a positional argument"

# ------------------------------------------------------------------ AE: a signal during panel validation
# Between the rename and a passing validate the new panel sits at PLUGIN_DIR unvalidated and the
# old one only in the backup: the cleanup must put the old one back, not delete both.
new_sandbox paneltrap
plugins="$SB/home/.config/omarchy/plugins"
mkdir -p "$plugins/clipboardspeech-panel"
printf 'x\n' > "$plugins/clipboardspeech-panel/PREVIOUS.md"
touch "$SB/validate-sleeps"
PATH="$SB/bin" HOME="$SB/home" XDG_CACHE_HOME="$SB/home/.cache" XDG_RUNTIME_DIR="$SB/run" \
    HYPR_BINDINGS_FILE="$SB/home/.config/hypr/bindings.lua" \
    OMARCHY_PLUGINS_DIR="$SB/home/.config/omarchy/plugins" \
    SPEECHIFY_TOKEN=sk_test "$SB/install.sh" > "$SB/term.out" 2>&1 </dev/null &
pid=$!
n=0
while [ ! -e "$plugins/clipboardspeech-panel/Panel.qml" ] && [ "$n" -lt 200 ]; do
    sleep 0.05; n=$((n + 1))
done
kill -TERM "$pid" 2>/dev/null
wait "$pid"; rc=$?
no_  "a signal during validation exits non-zero"     "$rc"
has_ "the interrupt is reported"                     "$(cat "$SB/term.out")" "the previous panel was restored"
eq   "the previous panel is back with its marker"    "$(cat "$plugins/clipboardspeech-panel/PREVIOUS.md" 2>/dev/null)" "x"
if [ -e "$plugins/clipboardspeech-panel/Panel.qml" ]; then
    fail "the unvalidated panel was left in place"
else
    pass "the unvalidated panel was taken back out"
fi
if ls -d "$plugins"/.clipboardspeech-* >/dev/null 2>&1; then
    fail "a panel backup or staging directory was left behind"
else
    pass "no panel backup or staging directory left behind"
fi

# ------------------------------------------------------------------ AF: a bind mixing quote styles
# `o.bind('A', "B", 'C')` is valid Lua: each argument is read with its own quote style.
new_sandbox mixedquote
printf '%s\n' "o.bind('ALT + X', \"Speak clipboard\", '/old/x/clipboard-speech speak')" \
    > "$SB/home/.config/hypr/bindings.lua"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
eq   "mixed-quote bind install exits 0"          "$rc" "0"
has_ "mixed-quote repoint is reported"           "$out" "repointed speak (ALT + X)"
eq   "mixed-quote bind is not duplicated"        "$(count_bind_any speak)" "1"
eq   "the real chord is preserved"               "$(grep -cF 'o.bind("ALT + X", "Speak clipboard"' "$SB/home/.config/hypr/bindings.lua")" "1"
has_ "the real label is preserved"               "$(bindings)" '"Speak clipboard"'
eq   "the stale path is gone"                    "$(grep -cF '/old/x' "$SB/home/.config/hypr/bindings.lua")" "0"

# ------------------------------------------------------------------ AG: a bind inside a --[[ ]] block
# A commented-out bind is not a bind: it must not count as found and must never be repointed.
new_sandbox blockcomment
blockfile="$SB/home/.config/hypr/bindings.lua"
cat > "$blockfile" <<'LUA'
--[[
o.bind("ALT + X", "Speak clipboard", "/old/checkout/clipboard-speech speak")
]]
o.bind("ALT + G", "Terminal", "kitty")
LUA
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
eq   "block-commented bind install exits 0"      "$rc" "0"
eq   "the block is left untouched"               "$(sed -n '1,3p' "$blockfile")" \
     '--[[
o.bind("ALT + X", "Speak clipboard", "/old/checkout/clipboard-speech speak")
]]'
no_has "a block-commented bind is not reported bound" "$out" "already bound"
eq   "one active speak bind exists"               "$(count_bind_active speak)" "1"
eq   "one active pause bind exists"               "$(count_bind_active pause)" "1"

# ------------------------------------------------------------------ AH: a path with a space is one word
# The command word is single-quoted for the shell Hyprland runs, and the result stays idempotent.
new_sandbox spaceword
spacey="$WORK/with space/checkout"
mkdir -p "$(dirname "$spacey")"
cp -a "$SB" "$spacey" && SB="$spacey"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
eq   "spaced-path install exits 0"               "$rc" "0"
has_ "the command word is single-quoted"        "$(bindings)" "'$SB/clipboard-speech' speak"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
eq   "second spaced-path run exits 0"            "$rc" "0"
has_ "the quoted bind is reported bound"        "$out" "already bound"
eq   "the quoted bind is not duplicated"        "$(count_bind speak)" "1"

# ------------------------------------------------------------------ AI: a trailing comment is not a bind
# Ownership comes from the parsed command field, never from the raw text: an unrelated line whose
# trailing comment mentions the action must keep its own command, and our bind is still appended.
new_sandbox trailingcomment
tfile="$SB/home/.config/hypr/bindings.lua"
printf '%s\n' \
    'o.bind("ALT + G", "Terminal", "kitty") -- was: o.bind("ALT + X", "Speak clipboard", "/old/x/clipboard-speech speak")' \
    "o.bind(\"ALT + X\", \"Speak clipboard\", \"'$SB/clipboard-speech' speak\") -- keep this comment" \
    > "$tfile"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
eq   "trailing-comment install exits 0"        "$rc" "0"
eq   "the unrelated bind is byte-identical"    "$(sed -n 1p "$tfile")" \
     'o.bind("ALT + G", "Terminal", "kitty") -- was: o.bind("ALT + X", "Speak clipboard", "/old/x/clipboard-speech speak")'
eq   "our bind keeps its chord, label and comment" "$(sed -n 2p "$tfile")" \
     "o.bind(\"ALT + X\", \"Speak clipboard\", \"'$SB/clipboard-speech' speak\") -- keep this comment"
has_ "our bind is still reported bound"        "$out" "speak already bound to ALT + X"
eq   "one bind points at this checkout"        "$(grep -cF "'$SB/clipboard-speech' speak" "$tfile")" "1"
no_has "the trailing comment is not a second bind" "$out" "is bound"
eq   "pause was appended once"                  "$(count_bind_active pause)" "1"

# ------------------------------------------------------------------ AJ: a wrapper is not our bind
# A bind running a wrapper called run-clipboard-speech has its own command: it is not ours, so it
# stays byte-identical and our bind is appended separately.
new_sandbox wrapperbind
wfile="$SB/home/.config/hypr/bindings.lua"
printf '%s\n' "o.bind(\"ALT + W\", \"Speak elsewhere\", \"$SB/bin/run-clipboard-speech speak\")" > "$wfile"
wrapper_line="$(sed -n 1p "$wfile")"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
eq   "wrapper bind install exits 0"             "$rc" "0"
eq   "the wrapper bind is byte-identical"       "$(sed -n 1p "$wfile")" "$wrapper_line"
has_ "our own bind was appended"                "$(bindings)" "'$SB/clipboard-speech' speak"
eq   "only our appended bind uses the quoted form" "$(grep -cF "'$SB/clipboard-speech' speak" "$wfile")" "1"
no_has "the wrapper is never reported bound"     "$out" "already bound to ALT + W"

# ------------------------------------------------------------------ AK: a read-only bindings file
# A write that cannot happen is a hard failure: no claim of success, and the file is left as it was.
new_sandbox readonly
rfile="$SB/home/.config/hypr/bindings.lua"
chmod 444 "$rfile"
before="$(sha256sum "$rfile" | cut -d' ' -f1)"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
no_  "read-only bindings abort the run"        "$rc"
has_ "the failure names the read-only file"    "$out" "not writable"
no_has "nothing claims the binds were appended" "$out" "appended"
eq   "read-only bindings are unchanged"        "$(sha256sum "$rfile" | cut -d' ' -f1)" "$before"
eq   "no temp file beside the read-only file"   "$(temps_beside_bindings '.clipboard-speech.*')" "0"

# ------------------------------------------------------------------ AL: hyprctl missing
# The binds are on disk but nothing reloaded them: the manual reload must stay pending.
new_sandbox nohyprctl
rm -f "$SB/bin/hyprctl"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
eq   "install without hyprctl exits 0"            "$rc" "0"
has_ "install without hyprctl writes the speak bind" "$(bindings)" "'$SB/clipboard-speech' speak"
has_ "install without hyprctl leaves the reload pending" "$out" \
     "reload Hyprland from a Hyprland session: hyprctl reload"

# ------------------------------------------------------------------ AM: a helper is not our bind
# Only an `o.bind(...)` line can be ours: unrelated Lua whose third quoted argument happens to name
# this CLI and action must stay byte-identical, and our bind is appended separately.
new_sandbox helperbind
hfile="$SB/home/.config/hypr/bindings.lua"
printf '%s\n' 'o.bind("ALT + G", "Terminal", "kitty")' \
    "local helpers = { key = \"speak\", label = \"Speak clipboard\", cmd = \"'$SB/clipboard-speech' speak\" }" > "$hfile"
helper_line="$(sed -n 2p "$hfile")"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
eq   "helper-call install exits 0"               "$rc" "0"
eq   "the helper line is byte-identical"          "$(sed -n 2p "$hfile")" "$helper_line"
eq   "the helper line is still the only one"      "$(grep -cF 'local helpers = {' "$hfile")" "1"
eq   "our bind is appended on its own line"       "$(grep -cF "o.bind(\"ALT + X\", \"Speak clipboard\", \"'$SB/clipboard-speech' speak\")" "$hfile")" "1"
no_has "the helper is never reported bound"     "$out" "already bound"

# ------------------------------------------------------------------ AN: a pre-existing config error
# Hyprland already had an unrelated error before the run: the appended binds parse cleanly, so the
# install succeeds and the warning says the errors predate it and are not from this change.
new_sandbox preexistingerrors
printf 'err: unrelated.lua:7: bad symbol\n' > "$SB/configerrors-before"
before_lines="$(wc -l < "$SB/home/.config/hypr/bindings.lua")"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
eq   "a pre-existing config error does not block the install" "$rc" "0"
has_ "the pre-existing error is reported"       "$out" "already there before this change"
has_ "the pre-existing error is not blamed on us" "$out" "not from the new binds"
no_has "the pre-existing error is not a rollback" "$out" "restored to its previous content"
eq   "the new speak bind is kept"                "$(count_bind speak)" "1"
eq   "the new pause bind is kept"                "$(count_bind pause)" "1"
eq   "both binds were written"                    "$(wc -l < "$SB/home/.config/hypr/bindings.lua")" "$((before_lines + 2))"

# ------------------------------------------------------------------ AO: the suite cannot leave the sandbox
# A parent shell exporting either target variable must not send the run at real user paths.
new_sandbox hermetic
decoy="$WORK/decoy"
mkdir -p "$decoy"
printf 'o.bind("ALT + K", "Terminal", "kitty")\n' > "$decoy/bindings.lua"
decoy_before="$(sha256sum "$decoy/bindings.lua" | cut -d' ' -f1)"
export HYPR_BINDINGS_FILE="$decoy/bindings.lua" OMARCHY_PLUGINS_DIR="$decoy/plugins"
out="$(SB_TOKEN=sk_test run_install "$SB/bin" 2>&1)"; rc=$?
unset HYPR_BINDINGS_FILE OMARCHY_PLUGINS_DIR
eq   "exported target paths do not change the exit code" "$rc" "0"
has_ "the sandbox bindings got the speak bind"  "$(bindings)" "'$SB/clipboard-speech' speak"
eq   "the decoy bindings are untouched"          "$(sha256sum "$decoy/bindings.lua" | cut -d' ' -f1)" "$decoy_before"
if [ -e "$decoy/plugins/clipboardspeech-panel" ]; then
    fail "the panel went to the exported OMARCHY_PLUGINS_DIR"
else
    pass "the exported plugins dir stays empty"
fi
if [ -d "$SB/home/.config/omarchy/plugins/clipboardspeech-panel" ]; then
    pass "the panel landed in the sandbox"
else
    fail "the panel did not land in the sandbox"
fi

# ------------------------------------------------------------------ report
printf '\n'
if [ "$fails" -eq 0 ]; then
    printf 'install.sh: all cases passed\n'
    exit 0
fi
printf 'install.sh: %d failed\n' "$fails"
exit 1
