#!/usr/bin/env bash
# Clipboard Speech — unattended installer.
#
# Does every step the README used to ask for by hand: dependency check, config.sh, API token,
# Hyprland keybindings and the Omarchy bar panel. Idempotent: running it twice changes nothing the
# second time. Never uses sudo; prints the pacman line when a package is missing.
#
#   ./install.sh                    install / update in place
#   ./install.sh --dry-run          print the plan, write nothing
#   ./install.sh --no-panel         skip the bar panel
#   ./install.sh --no-keys          skip the Hyprland keybindings
#   ./install.sh --no-restart       do not restart the Omarchy shell
#   ./install.sh --section left     panel section (default: tray)
#
# The token is never an argument: argv is visible in ps and kept in shell history. It is read from
# stdin, then from SPEECHIFY_TOKEN in the environment, then from config.sh/.env.local, then asked.
#
# Exit codes: 0 installed (possibly with pending manual steps), 1 failed, 2 bad usage.
set -uo pipefail

SELF_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
CLI="$SELF_DIR/clipboard-speech"
BINDINGS_FILE="${HYPR_BINDINGS_FILE:-$HOME/.config/hypr/bindings.lua}"
PLUGIN_ROOT="${OMARCHY_PLUGINS_DIR:-$HOME/.config/omarchy/plugins}"
PLUGIN_DIR="$PLUGIN_ROOT/clipboardspeech-panel"
PLUGIN_ID="clipboardspeech.panel"
CHORDS=(speak pause)
declare -A DEFAULT_CHORD=([speak]="ALT + X" [pause]="ALT + C")
declare -A BIND_LABEL=([speak]="Speak clipboard" [pause]="Pause / resume speech")
REQUIRED_PKGS=(jq curl mpv socat wl-clipboard libnotify)

DRY_RUN=0
DO_PANEL=1
DO_KEYS=1
DO_RESTART=1
SECTION="tray"
PENDING=()

if [ -t 1 ]; then B=$'\033[1m'; DIM=$'\033[2m'; RED=$'\033[31m'; GRN=$'\033[32m'; YEL=$'\033[33m'; R=$'\033[0m'
else B=""; DIM=""; RED=""; GRN=""; YEL=""; R=""; fi

step() { printf '%s==>%s %s\n' "$B" "$R" "$*"; }
ok()   { printf '  %sok%s   %s\n' "$GRN" "$R" "$*"; }
skip() { printf '  %s--%s   %s\n' "$DIM" "$R" "$*"; }
warn() { printf '  %swarn%s %s\n' "$YEL" "$R" "$*" >&2; }
die()  { printf '%serror%s %s\n' "$RED" "$R" "$*" >&2; exit 1; }
would() { printf '  %swould%s %s\n' "$DIM" "$R" "$*"; }

usage() { sed -n '2,18p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }
usage_error() { printf '%s\n\n' "$1" >&2; usage >&2; exit 2; }
unknown_arg() {  # $1=raw argument; the flag name only, never the value after `=`
    # `--token=sk_live_...` is a real secret someone still types: echoing it would print it to the
    # terminal and to every log of the session. A positional argument gets a generic label.
    case "$1" in
        -*)  printf '%s' "${1%%=*}" ;;
        *)   printf 'a positional argument' ;;
    esac
}
need_value() {  # $1=option $2=its value: missing, empty or flag-like values are a usage error
    [ -n "${2:-}" ] && [ "${2#--}" = "$2" ] \
        || usage_error "$1 needs a value (not empty, not another --option)"
}

# ---------------------------------------------------------------- temp state
# Every path below is created later, and the single cleanup trap is the only place that removes
# them: an interrupted run must never leave a truncated bindings file, a half-swapped panel or a
# stray temp file behind. Empty means "nothing to clean up".
SNAPSHOT=""
WORK=""
BINDINGS_TARGET=""
BINDINGS_DIR=""
BINDINGS_PENDING=0
PANEL_STAGING=""
PANEL_BACKUP=""
PANEL_COMMITTED=0

restore_bindings() {  # put the snapshot back with a rename, inside the bindings directory
    [ -n "${SNAPSHOT:-}" ] && [ -f "$SNAPSHOT" ] && [ -n "${BINDINGS_DIR:-}" ] \
        && [ -n "${BINDINGS_TARGET:-}" ] || return 1
    local restore
    restore="$(mktemp "$BINDINGS_DIR/.clipboard-speech.restore.XXXXXX")" || return 1
    if cp -p -- "$SNAPSHOT" "$restore" && mv -f -- "$restore" "$BINDINGS_TARGET"; then
        return 0
    fi
    rm -f -- "$restore"
    return 1
}

cleanup() {
    local rc=$?
    trap - EXIT INT TERM HUP
    set +e
    # A bindings write that never got past `hyprctl configerrors` is rolled back here, so a signal
    # in that window cannot leave a file Hyprland refuses to parse.
    if [ "${BINDINGS_PENDING:-0}" -eq 1 ]; then
        BINDINGS_PENDING=0
        if [ -n "${SNAPSHOT:-}" ] && restore_bindings; then
            warn "interrupted after writing $BINDINGS_FILE; the previous content was restored"
            command -v hyprctl >/dev/null 2>&1 && hyprctl reload >/dev/null 2>&1
        else
            warn "interrupted after writing $BINDINGS_FILE; the previous copy is at ${SNAPSHOT:-unknown}"
            SNAPSHOT=""   # leave it on disk: the warning above points at it
        fi
    fi
    # The old panel goes back before it is deleted: an interrupted swap must not leave the user
    # without a panel, nor an orphan copy of the plugin id behind.
    if [ -n "${PANEL_STAGING:-}" ]; then
        rm -rf -- "$PANEL_STAGING"
        PANEL_STAGING=""
    fi
    if [ -n "${PANEL_BACKUP:-}" ] && [ -e "$PANEL_BACKUP" ]; then
        if [ "${PANEL_COMMITTED:-0}" -eq 0 ]; then
            # The rename may already have put the unvalidated panel at $PLUGIN_DIR: it goes away
            # too, or the user is left with a panel the shell refuses and no previous one.
            [ -e "$PLUGIN_DIR" ] && rm -rf -- "$PLUGIN_DIR"
            if mv -- "$PANEL_BACKUP" "$PLUGIN_DIR"; then
                warn "interrupted mid-swap; the previous panel was restored"
            else
                warn "could not restore the previous panel; it is still at $PANEL_BACKUP"
                PANEL_BACKUP=""   # leave it on disk: the warning above points at it
            fi
        fi
        [ -n "$PANEL_BACKUP" ] && rm -rf -- "$PANEL_BACKUP"
    fi
    [ -n "${SNAPSHOT:-}" ] && rm -f -- "$SNAPSHOT"
    if [ -n "${WORK:-}" ]; then
        rm -f -- "$WORK" "$WORK.next"
    fi
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run)    DRY_RUN=1 ;;
        --no-panel)   DO_PANEL=0 ;;
        --no-keys)    DO_KEYS=0 ;;
        --no-restart) DO_RESTART=0 ;;
        --section)    need_value "$1" "${2:-}"; SECTION="$2"; shift ;;
        --section=*)  SECTION="${1#*=}"; need_value "--section" "$SECTION" ;;
        -h|--help)    usage; exit 0 ;;
        *)            usage_error "unknown argument: $(unknown_arg "$1")" ;;
    esac
    shift
done

[ -x "$CLI" ] || die "missing executable: $CLI (you are running install.sh from an incomplete checkout)"

# ---------------------------------------------------------------- 1. dependencies
step "Dependencies"
missing=()
for cmd in jq curl mpv socat wl-paste notify-send; do
    command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
done
if [ ${#missing[@]} -gt 0 ]; then
    warn "missing: ${missing[*]}"
    printf '  Install them with:\n    sudo pacman -S %s\n' "${REQUIRED_PKGS[*]}" >&2
    if [ "$DRY_RUN" -eq 0 ]; then
        die "stopping: a keybind pointing at a CLI without its dependencies would fail silently"
    fi
    PENDING+=("install packages: sudo pacman -S ${REQUIRED_PKGS[*]}")
else
    ok "jq, curl, mpv, socat, wl-paste, notify-send"
fi
command -v hyprctl >/dev/null 2>&1 || warn "hyprctl not found: keybindings cannot be reloaded here"
command -v omarchy >/dev/null 2>&1 || { [ "$DO_PANEL" -eq 1 ] && warn "omarchy not found: the bar panel is Omarchy-only"; }

# ---------------------------------------------------------------- 2. config.sh
step "Settings file"
if [ -f "$SELF_DIR/config.sh" ]; then
    if [ "$(stat -c '%a' "$SELF_DIR/config.sh")" != "600" ]; then
        if [ "$DRY_RUN" -eq 1 ]; then would "chmod 600 config.sh"; else
            chmod 600 "$SELF_DIR/config.sh" && ok "config.sh forced to mode 600"
        fi
    else
        ok "config.sh exists (kept, mode 600)"
    fi
else
    if [ "$DRY_RUN" -eq 1 ]; then
        would "create config.sh from config.example.sh (mode 600)"
    else
        cp "$SELF_DIR/config.example.sh" "$SELF_DIR/config.sh" && chmod 600 "$SELF_DIR/config.sh" \
            && ok "config.sh created from config.example.sh (mode 600)"
    fi
fi

# ---------------------------------------------------------------- 3. token
step "API token"
existing_token() {
    # Same resolution as clipboard-speech: SPEECHIFY_TOKEN, SPEECHIFY_API_KEY, TOKEN, then a
    # dotenv file holding nothing but the bare token on its last line.
    (
        set +u
        for f in "$SELF_DIR/config.sh" "$SELF_DIR/.env.local"; do
            [ -f "$f" ] && . "$f" 2>/dev/null
        done
        tk="${SPEECHIFY_TOKEN:-${SPEECHIFY_API_KEY:-${TOKEN:-}}}"
        if [ -z "$tk" ] && [ -f "$SELF_DIR/.env.local" ]; then
            candidate="$(grep -vE '^[[:space:]]*(#|$)' "$SELF_DIR/.env.local" 2>/dev/null | tail -n 1)"
            case "$candidate" in '' | *=*) ;; *) tk="$candidate" ;; esac
        fi
        printf '%s' "$tk"
    )
}

TOKEN_SOURCE=""
# Never argv: a token in the command line shows up in ps and stays in shell history. stdin first,
# then the environment, then the files that already hold it, then the prompt on a terminal.
TOKEN=""
if [ ! -t 0 ]; then
    IFS= read -r TOKEN || true
fi
[ -n "$TOKEN" ] || TOKEN="${SPEECHIFY_TOKEN:-}"
TOKEN="$(printf '%s' "$TOKEN" | tr -d '[:space:]')"
if [ -n "$TOKEN" ]; then
    TOKEN_SOURCE="given"
elif [ -n "$(existing_token)" ]; then
    TOKEN_SOURCE="file"
elif [ -t 0 ] && [ "$DRY_RUN" -eq 0 ]; then
    printf '  Speechify API token (leave empty to set it later): '
    IFS= read -r -s TOKEN; printf '\n'
    [ -n "$TOKEN" ] && TOKEN_SOURCE="given"
fi

case "$TOKEN_SOURCE" in
    given)
        if [ "$DRY_RUN" -eq 1 ]; then
            would "validate the token and write it to .env.local (mode 600)"
        elif printf '%s' "$TOKEN" | "$CLI" set-token >/dev/null 2>&1; then
            ok "token validated and saved to .env.local (mode 600)"
        else
            warn "the token did not validate; not saved (check it at platform.speechify.ai)"
            PENDING+=("retry the token: $CLI set-token (paste it; read from stdin, never argv)")
        fi
        ;;
    file)
        ok "token already configured (config.sh or .env.local)"
        ;;
    *)
        warn "no token yet: everything else is installed, speech will answer 401"
        PENDING+=("add the token: $CLI set-token (paste it; read from stdin, never argv)")
        ;;
esac

# ---------------------------------------------------------------- 4. keybindings
lua_path() {  # $1=path; escaped to sit inside a double-quoted Lua string (\\ and \")
    local s="${1//\\/\\\\}"
    printf '%s' "${s//\"/\\\"}"
}
shell_word() {  # $1=word; one POSIX single-quoted word, so `sh -c` sees the path verbatim
    local s="${1//\'/\'\\\'\'}"
    printf "'%s'" "$s"
}
lua_bind() {  # $1=chord $2=label $3=action; one o.bind line pointing at this checkout
    printf 'o.bind("%s", "%s", "%s %s")' \
        "$(lua_path "$1")" "$(lua_path "$2")" "$ESCAPED_CLI" "$3"
}
# Escaped once: the line emitted and the line compared against must be the same text. The command
# word is quoted for the shell Hyprland runs it in, so a path with a space still starts the CLI.
ESCAPED_CLI="$(lua_path "$(shell_word "$CLI")")"
active_lines() {  # only the original lines that are active code: no --[[ ]] block, no -- comment
    # A bind inside a block comment is not a bind: counting it would hide the missing chord.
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
                return out                              # a plain -- comment ends the code of the line
            }
            return out
        }
        { if (code($0) !~ /[^[:space:]]/) next; print }
    ' "$BINDINGS_FILE" 2>/dev/null
}
bind_lines_for() {  # active `o.bind(...)` lines whose parsed command field binds exactly $1
    # Ownership needs both halves. The line must be one of our o.bind(...) calls, and the third
    # argument must run this CLI for that action: a helper, a table entry or any other Lua whose
    # text merely names the CLI is not ours to rewrite, and repointing it would destroy unrelated
    # config. Only the parsed field decides, never a grep, and the legacy bare form still matches.
    [ -f "$BINDINGS_FILE" ] || return 0
    local line code
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        code="${line#"${line%%[![:space:]]*}"}"   # leading blanks are not a different construct
        case "$code" in o.bind\(*) ;; *) continue ;; esac
        owns_action "$(quoted_field "$line" 3)" "$1" && printf '%s\n' "$line"
    done <<< "$(active_lines)"
    return 0    # the loop's last test is not this function's answer: a caller pipes the output
}
count_binds_for() {  # how many active lines parse as our bind of $1; always prints a number
    [ -f "$BINDINGS_FILE" ] || { printf '0'; return 0; }
    local n
    n="$(bind_lines_for "$1" | grep -c .)" || n=0
    printf '%s' "${n:-0}"
}
quoted_field() {  # $1=line $2=index of the quoted span (1-based); each span keeps its own style
    # One left-to-right scan: a span opens on " or ' and closes on that same character, so a line
    # mixing styles -- o.bind('A', "B", 'C') -- yields A, B, C instead of B, C, "". A backslash
    # escapes the next character, so an escaped quote inside the path (a checkout whose name holds
    # a `"`) does not end the field; the escape is kept, matching the emitted text.
    printf '%s' "$1" | awk -v n="$2" '
        { c = 0; s = ""; inq = 0; q = ""; esc = 0
          for (i = 1; i <= length($0); i++) { ch = substr($0, i, 1)
              if (esc) { esc = 0; if (inq) s = s ch; continue }
              if (ch == "\\") { esc = 1; if (inq) s = s ch; continue }
              if (inq) {
                  if (ch == q) { c++; if (c == n) { print s; exit } s = ""; inq = 0 }
                  else s = s ch
              } else if (ch == "\"" || ch == "\047") { inq = 1; q = ch }
          }
        }'
}
owns_action() {  # $1=command field $2=action; true only when that field runs this CLI for $2
    # The field is parsed, never grepped: its last whitespace-separated word must be exactly the
    # action, and the executable word before it must end in `clipboard-speech` -- quoted for the
    # shell, as lua_bind emits it, or the legacy bare form this project installed earlier. A wrapper
    # called run-clipboard-speech, a label or a trailing comment therefore never matches.
    local field="$1" action="$2" exe act
    case "$field" in *[[:space:]]*) ;; *) return 1 ;; esac
    act="${field##*[[:space:]]}"
    [ "$act" = "$action" ] || return 1
    exe="${field%[[:space:]]*}"
    case "$exe" in           # one pair of POSIX single quotes around the command word
        \'*\') exe="${exe#\'}"; exe="${exe%\'}"; exe="${exe//\\\'/\'}" ;;
    esac
    [ "${exe##*[/\\]}" = "clipboard-speech" ]
}
new_error_lines() {  # $1=baseline output $2=output after the change; lines the baseline did not report
    # Sets of non-empty lines, never counts: the same pre-existing error may survive the reload.
    local line
    while IFS= read -r line; do
        [ -n "${line//[[:space:]]/}" ] || continue
        printf '%s\n' "$1" | grep -qxF -- "$line" || printf '%s\n' "$line"
    done <<< "$2"
}
repoint_line() {  # $1=old line $2=replacement; rewrites $WORK
    # 0 = replaced, 2 = the line is already gone, 1 = still there (awk could not match it).
    # Values travel through the environment: `awk -v` would reprocess backslashes, so a line
    # holding C:\notes never matched while the script still claimed success.
    local old="$1" new="$2" before="0" after="0"
    before="$(grep -cF -- "$old" "$WORK" 2>/dev/null)" || before=0
    [ "${before:-0}" -gt 0 ] || return 2
    OLD="$old" NEW="$new" awk '$0 == ENVIRON["OLD"] { print ENVIRON["NEW"]; next } { print }' \
        "$WORK" > "$WORK.next" || return 1
    after="$(grep -cF -- "$old" "$WORK.next" 2>/dev/null)" || after=0
    chmod "$(stat -c '%a' -- "$BINDINGS_TARGET")" -- "$WORK.next" 2>/dev/null
    mv -f -- "$WORK.next" "$WORK" || return 1
    [ "${after:-0}" -lt "$before" ] && return 0
    return 1
}

if [ "$DO_KEYS" -eq 1 ]; then
    step "Hyprland keybindings ($BINDINGS_FILE)"
    if [ ! -f "$BINDINGS_FILE" ]; then
        warn "no bindings file at $BINDINGS_FILE"
        printf '  Add these lines where you keep your binds, then run hyprctl reload:\n' >&2
        for action in "${CHORDS[@]}"; do
            printf '    %s\n' "$(lua_bind "${DEFAULT_CHORD[$action]}" "${BIND_LABEL[$action]}" "$action")" >&2
        done
        PENDING+=("add the two o.bind lines to $BINDINGS_FILE")
    elif ! grep -q 'o\.bind(' "$BINDINGS_FILE"; then
        warn "$BINDINGS_FILE does not use the o.bind(...) style; not touching it"
        PENDING+=("add the two o.bind lines to $BINDINGS_FILE")
    else
        if [ "$DRY_RUN" -eq 0 ]; then
            # Edit beside the real file so the commit is a single rename: a symlinked
            # bindings.lua (stow, chezmoi) stays a symlink and a killed run leaves no half file.
            BINDINGS_TARGET="$(readlink -f -- "$BINDINGS_FILE" 2>/dev/null)"
            [ -n "$BINDINGS_TARGET" ] || BINDINGS_TARGET="$BINDINGS_FILE"
            BINDINGS_DIR="$(dirname -- "$BINDINGS_TARGET")"
            # A bindings file somebody made read-only is not ours to rewrite: say so before
            # creating anything, instead of chmod-ing a copy and quietly dropping the protection.
            [ -w "$BINDINGS_FILE" ] \
                || die "$BINDINGS_FILE is not writable; make it writable and re-run (nothing was changed)"
            SNAPSHOT="$(mktemp "$BINDINGS_DIR/.clipboard-speech.snapshot.XXXXXX")" \
                || die "cannot create a temporary file next to $BINDINGS_TARGET"
            WORK="$(mktemp "$BINDINGS_DIR/.clipboard-speech.work.XXXXXX")" \
                || die "cannot create a temporary file next to $BINDINGS_TARGET"
            cp -p -- "$BINDINGS_FILE" "$SNAPSHOT" || die "cannot snapshot $BINDINGS_FILE"
            cp -p -- "$BINDINGS_FILE" "$WORK" || die "cannot copy $BINDINGS_FILE"
            # cp -p also copies the mode: a copy that lost its write bit cannot be appended to.
            chmod u+w -- "$WORK" || die "cannot make $WORK writable"
        fi

        changed=0
        append_block=""
        for action in "${CHORDS[@]}"; do
            newline="$(lua_bind "${DEFAULT_CHORD[$action]}" "${BIND_LABEL[$action]}" "$action")"
            found=0
            while IFS= read -r line; do
                [ -n "$line" ] || continue
                found=1
                chord="$(quoted_field "$line" 1)"
                label="$(quoted_field "$line" 2)"
                script="$(quoted_field "$line" 3)"
                if [ "$script" = "$ESCAPED_CLI $action" ]; then
                    ok "$action already bound to $chord"
                    continue
                fi
                # A bind left over from another checkout would run a script that is not there.
                repointed="$(lua_bind "$chord" "${label:-${BIND_LABEL[$action]}}" "$action")"
                if [ "$DRY_RUN" -eq 1 ]; then
                    would "repoint $action from $script to $CLI"
                else
                    repoint_rc=0
                    repoint_line "$line" "$repointed" || repoint_rc=$?
                    case "$repoint_rc" in
                        0) changed=1
                           ok "repointed $action ($chord) to this checkout" ;;
                        2) skip "$action was already repointed by an earlier line" ;;
                        *) warn "could not repoint $action; edit this line by hand: $line" ;;
                    esac
                fi
            done <<< "$(bind_lines_for "$action")"
            if [ "$found" -eq 0 ]; then
                if [ "$DRY_RUN" -eq 1 ]; then
                    would "append: $newline"
                else
                    append_block+="$newline"$'\n'
                fi
            fi
        done

        if [ -n "$append_block" ]; then
            # One checked append, without gluing onto a last line that lost its newline. A failing
            # append is a hard failure: the unchanged copy must never be renamed over the target,
            # and nothing may claim the binds were written. WORK is a copy, so the target is intact.
            if ! { [ -z "$(tail -c1 "$WORK")" ] || printf '\n'; printf '%s' "$append_block"; } \
                    >> "$WORK"; then
                die "cannot append the bind(s) to $WORK; $BINDINGS_TARGET was left untouched"
            fi
            changed=1
            ok "appended $(printf '%s' "$append_block" | wc -l) bind(s)"
        fi

        if [ "$changed" -eq 1 ] && [ "$DRY_RUN" -eq 0 ]; then
            # What Hyprland already complained about, read once before the file changes: a machine
            # with a pre-existing error must stay installable, and that error is never blamed on us.
            pre_errors=""
            pre_rc=0
            if command -v hyprctl >/dev/null 2>&1; then
                pre_errors="$(hyprctl configerrors 2>/dev/null)" || pre_rc=$?
            fi
            # One rename, never a redirect: a signal cannot truncate the file it replaces.
            mv -f -- "$WORK" "$BINDINGS_TARGET" || die "cannot replace $BINDINGS_TARGET"
            WORK=""
            BINDINGS_PENDING=1
            if command -v hyprctl >/dev/null 2>&1; then
                reload_rc=0
                hyprctl reload >/dev/null 2>&1 || reload_rc=$?
                errs=""
                errors_rc=0
                errs="$(hyprctl configerrors 2>/dev/null)" || errors_rc=$?
                if [ "$reload_rc" -ne 0 ]; then
                    # The file is on disk but no compositor read it: say so, never claim success.
                    BINDINGS_PENDING=0
                    warn "hyprctl reload failed (exit $reload_rc): Hyprland has not read the new binds"
                    PENDING+=("reload Hyprland from a Hyprland session: hyprctl reload")
                elif [ "$errors_rc" -ne 0 ]; then
                    # No answer is no verdict: keep the new file, but do not call it clean.
                    BINDINGS_PENDING=0
                    warn "hyprctl configerrors failed (exit $errors_rc): the new binds were not verified"
                    PENDING+=("reload Hyprland from a Hyprland session, then check: hyprctl configerrors")
                elif [ "$pre_rc" -ne 0 ]; then
                    # No baseline either, so nothing can be attributed: keep the binds, stay pending.
                    BINDINGS_PENDING=0
                    warn "hyprctl configerrors failed before the change: the new binds were not verified"
                    PENDING+=("reload Hyprland from a Hyprland session, then check: hyprctl configerrors")
                elif [ -n "$(new_error_lines "$pre_errors" "$errs")" ]; then
                    if restore_bindings; then
                        BINDINGS_PENDING=0
                        hyprctl reload >/dev/null 2>&1
                        die "hyprctl reported config errors; $BINDINGS_FILE restored to its previous content:
$errs"
                    fi
                    # BINDINGS_PENDING stays set: the cleanup retries the restore and keeps the
                    # snapshot when it fails, so the only copy of the old content is never deleted.
                    die "hyprctl reported config errors and $BINDINGS_FILE could not be rewritten; the previous content is at $SNAPSHOT:
$errs"
                elif [ -n "$errs" ]; then
                    # The same errors were there before the append: our change is clean, so it stays.
                    BINDINGS_PENDING=0
                    warn "these Hyprland config errors were already there before this change and are not from the new binds:
$errs"
                else
                    # Only with a clean parse is the new content the accepted one.
                    BINDINGS_PENDING=0
                    ok "Hyprland reloaded without config errors"
                fi
            else
                # No hyprctl here: nothing can parse the file, so there is no window to guard --
                # but nothing reloaded them either, so the manual reload stays pending.
                BINDINGS_PENDING=0
                warn "hyprctl not found: the binds are written but nothing reloaded them"
                PENDING+=("reload Hyprland from a Hyprland session: hyprctl reload")
            fi
        fi

        # A duplicate is the user's line, not ours: report it and never delete it.
        for action in "${CHORDS[@]}"; do
            n_binds="$(count_binds_for "$action")"
            if [ "${n_binds:-0}" -gt 1 ]; then
                warn "$action is bound $n_binds times in $BINDINGS_FILE: remove the extra line by hand"
                PENDING+=("delete the extra $action bind from $BINDINGS_FILE (install.sh never removes a bind)")
            fi
        done
    fi
else
    step "Hyprland keybindings"; skip "skipped (--no-keys)"
fi

# ---------------------------------------------------------------- 5. bar panel
if [ "$DO_PANEL" -eq 1 ]; then
    step "Omarchy bar panel ($PLUGIN_DIR)"
    if ! command -v omarchy >/dev/null 2>&1; then
        warn "omarchy not found: the panel only loads inside Omarchy's shell"
        PENDING+=("install the panel from an Omarchy session, or copy it by hand")
    elif [ "$DRY_RUN" -eq 1 ]; then
        would "replace $PLUGIN_DIR with this checkout's panel/"
        would "set barWidget scriptPath to $CLI"
        would "omarchy plugin enable $PLUGIN_ID --section $SECTION"
        [ "$DO_RESTART" -eq 1 ] && would "omarchy restart shell"
    else
        mkdir -p "$PLUGIN_ROOT" || die "cannot create $PLUGIN_ROOT"
        # Stage on the same filesystem so the swap is a rename, and keep the old panel until the
        # new one is in place: an interrupted run must never leave the user without a panel.
        PANEL_STAGING="$(mktemp -d "$PLUGIN_ROOT/.clipboardspeech-staging.XXXXXX" 2>/dev/null)" \
            || PANEL_STAGING="$(mktemp -d)" || die "cannot create a temporary directory"
        cp -a "$SELF_DIR/panel/." "$PANEL_STAGING/" || die "cannot copy panel/"
        # The checkout may live anywhere: point the copied manifest at the real script.
        if jq --arg p "$CLI" '
              .barWidget.defaults.scriptPath = $p
            | .barWidget.schema = [.barWidget.schema[] | if .key == "scriptPath" then .defaultValue = $p else . end]
        ' "$PANEL_STAGING/manifest.json" > "$PANEL_STAGING/manifest.json.tmp"; then
            mv "$PANEL_STAGING/manifest.json.tmp" "$PANEL_STAGING/manifest.json"
        else
            die "cannot patch the copied manifest (is it valid JSON?)"
        fi

        if [ -e "$PLUGIN_DIR" ]; then
            PANEL_BACKUP="$PLUGIN_ROOT/.clipboardspeech-panel.previous.$$"
            rm -rf -- "$PANEL_BACKUP"
            if ! mv -- "$PLUGIN_DIR" "$PANEL_BACKUP"; then
                PANEL_BACKUP=""
                die "cannot move the existing panel aside; nothing was changed"
            fi
        fi
        # One rename puts the complete new panel in place. Until PANEL_COMMITTED is set the
        # cleanup restores the backup, so a signal here cannot leave the user without a panel.
        mv -- "$PANEL_STAGING" "$PLUGIN_DIR" \
            || die "cannot install the panel; the previous one is restored on exit"
        PANEL_STAGING=""
        ok "panel copied to $PLUGIN_DIR (scriptPath -> $CLI)"

        # The previous panel is the only working one: it is deleted only once the shell accepted
        # the new one, never before.
        if omarchy plugin validate "$PLUGIN_DIR" >/dev/null 2>&1; then
            PANEL_COMMITTED=1
            if [ -n "$PANEL_BACKUP" ]; then
                rm -rf -- "$PANEL_BACKUP"
                PANEL_BACKUP=""
            fi
            ok "manifest validated"
        else
            warn "omarchy plugin validate failed; the shell would refuse this panel"
            rm -rf -- "$PLUGIN_DIR"
            if [ -n "$PANEL_BACKUP" ]; then
                if mv -- "$PANEL_BACKUP" "$PLUGIN_DIR"; then
                    PANEL_BACKUP=""
                    warn "the previous panel was put back in place"
                else
                    warn "could not restore the previous panel; it is still at $PANEL_BACKUP"
                    PANEL_BACKUP=""
                fi
            fi
            # Nothing is left to restore, so the cleanup must not touch the panel any more.
            PANEL_COMMITTED=0
            PENDING+=("fix panel/manifest.json in this checkout and re-run: ./install.sh")
            skip "plugin not enabled and the shell was not restarted (the panel did not validate)"
        fi
        if [ "$PANEL_COMMITTED" -eq 1 ]; then
            if omarchy plugin enable "$PLUGIN_ID" --section "$SECTION" >/dev/null 2>&1; then
                ok "plugin enabled in section $SECTION"
            else
                warn "could not enable $PLUGIN_ID automatically"
                PENDING+=("enable the panel: omarchy plugin enable $PLUGIN_ID --section $SECTION")
            fi
            if [ "$DO_RESTART" -eq 1 ]; then
                if omarchy restart shell >/dev/null 2>&1; then ok "shell restarted"
                else warn "could not restart the shell"; PENDING+=("restart the shell: omarchy restart shell"); fi
            else
                skip "shell not restarted (--no-restart)"
            fi
        fi
    fi
else
    step "Omarchy bar panel"; skip "skipped (--no-panel)"
fi

# ---------------------------------------------------------------- report
step "Done"
if [ "$DRY_RUN" -eq 1 ]; then
    printf '  %sdry run: nothing was written.%s\n' "$DIM" "$R"
else
    printf '  Test it: copy some text and press your speak chord, or run %s speak\n' "$CLI"
    printf '  Check  : %s keys   %s usage\n' "$CLI" "$CLI"
fi
if [ ${#PENDING[@]} -gt 0 ]; then
    printf '  %sStill to do:%s\n' "$YEL" "$R"
    for item in "${PENDING[@]}"; do printf '    - %s\n' "$item"; done
fi
exit 0
