#!/bin/bash
#
# Shokz Auto-Fill installer.
#
# Double-click this file, or run it from a terminal.
#
# FIRST RUN installs everything:
#   * the fill script under ~/Library/Application Support/ShokzAutoFill
#   * the config (with the password) under ~/.config/shokz-auto-fill, mode 600
#   * a LaunchAgent that runs the script whenever /Volumes changes
#
# LATER RUNS detect the existing installation and let you update individual
# settings - song count, playlist/source, Navidrome URL(s), device, login - or
# reinstall the script and agent. Only what you pick is changed.
#
# The script and agent read the config at run time, so changing a *setting* needs
# no reload. Reinstalling the agent is still useful to re-request the
# removable-volume permission (which macOS ties to the interpreter's path and can
# lose after a Homebrew bash upgrade).
set -u

cd "$(dirname "$0")" || exit 1
# shellcheck source=lib/common.sh
. ./lib/common.sh

say "=== $APP_NAME installer ==="
say ""

# ---------------------------------------------------------------- prerequisites
command -v curl >/dev/null 2>&1 || die "curl is required."
if ! command -v jq >/dev/null 2>&1; then
    command -v brew >/dev/null 2>&1 || die "jq is required (brew install jq)."
    say "Installing jq ..."
    HOMEBREW_NO_AUTO_UPDATE=1 brew install jq >/dev/null 2>&1 || die "brew install jq failed."
fi

# ------------------------------------------------------------------- logging
# From here on, everything on screen is mirrored into a timestamped log, and the URL
# checks add depth of their own. The log records the reasoning, not only results.
log_init
trap '_interrupted' INT TERM
if [ -n "$SHOKZ_LOG" ]; then
    log_env
    exec 3>&1 4>&2
    exec > >(tee -a "$SHOKZ_LOG") 2>&1
    trap '_restore_output' EXIT
else
    say "could not create a log file; continuing without one"
fi

# ------------------------------------------------------------- what is installed
CUR_DEVICE=""
CUR_URLS=""
CUR_USER=""
CUR_PASS=""
CUR_SONGS="50"
CUR_PL_ID=""
CUR_PL_NAME=""
HAVE_CONFIG=0
if [ -r "$CONFIG" ]; then
    HAVE_CONFIG=1
    # shellcheck source=/dev/null
    . "$CONFIG"
    CUR_DEVICE="${DEVICE_NAME:-}"
    CUR_URLS="${ND_URLS:-}"
    CUR_USER="${ND_USER:-}"
    CUR_PASS="${ND_PASS:-}"
    CUR_SONGS="${SONG_COUNT:-50}"
    CUR_PL_ID="${PLAYLIST_ID:-}"
    CUR_PL_NAME="${PLAYLIST_NAME:-}"
fi

format_source() {
    local pid="${1:-}" pname="${2:-}"
    if [ -n "$pname" ]; then
        printf 'playlist: %s' "$pname"
    elif [ -n "$pid" ]; then
        printf 'playlist id: %s' "$pid"
    else
        printf 'all songs (random)'
    fi
}
HAVE_SCRIPT=0; [ -x "$SCRIPT_DEST" ] && HAVE_SCRIPT=1
HAVE_PLIST=0;  [ -f "$PLIST_DEST" ]  && HAVE_PLIST=1
AGENT_LOADED=0
launchctl list "$LABEL" >/dev/null 2>&1 && AGENT_LOADED=1

INSTALLED=0
{ [ "$HAVE_CONFIG" = 1 ] || [ "$HAVE_PLIST" = 1 ] || [ "$HAVE_SCRIPT" = 1 ]; } && INSTALLED=1

log ""
log "--- existing installation ---"
log "config          : $([ "$HAVE_CONFIG" = 1 ] && echo present || echo missing)  $CONFIG"
log "script          : $([ "$HAVE_SCRIPT" = 1 ] && echo present || echo missing)  $SCRIPT_DEST"
log "plist           : $([ "$HAVE_PLIST" = 1 ] && echo present || echo missing)  $PLIST_DEST"
log "agent loaded    : $AGENT_LOADED  ($LABEL)"
log "=> treated as   : $([ "$INSTALLED" = 1 ] && echo 'existing install (update)' || echo 'fresh install')"

# ---------------------------------------------------- choose what to update
DO_DEVICE=1; DO_URLS=1; DO_LOGIN=1; DO_SONGS=1; DO_PLAYLIST=1; DO_REFRESH=1

if [ "$INSTALLED" = 1 ]; then
    CUR_SRC_LABEL="$(format_source "$CUR_PL_ID" "$CUR_PL_NAME")"
    say "An existing installation was found."
    say "  config : $([ "$HAVE_CONFIG" = 1 ] && echo "$CONFIG" || echo 'missing')"
    say "  script : $([ "$HAVE_SCRIPT" = 1 ] && echo 'present' || echo 'missing')  ($SCRIPT_DEST)"
    if [ "$AGENT_LOADED" = 1 ]; then
        say "  agent  : loaded  ($LABEL)"
    elif [ "$HAVE_PLIST" = 1 ]; then
        say "  agent  : installed but not loaded  ($LABEL)"
    else
        say "  agent  : missing  ($LABEL)"
    fi
    say ""
    say "Current settings:"
    say "  device     : ${CUR_DEVICE:-<unset>}"
    say "  url(s)     : ${CUR_URLS:-<unset>}"
    say "  login      : ${CUR_USER:-<unset>}   password: $([ -n "$CUR_PASS" ] && echo 'stored' || echo 'MISSING')"
    say "  source     : ${CUR_SRC_LABEL}"
    say "  songs/fill : ${CUR_SONGS:-50}"
    say ""
    say "What would you like to update?  (one number, several separated by spaces, or 'a')"
    say "  1) song count          (now ${CUR_SONGS:-50})"
    say "  2) playlist / source   (now ${CUR_SRC_LABEL})"
    say "  3) Navidrome URL(s)"
    say "  4) device              (now ${CUR_DEVICE:-<unset>})"
    say "  5) login               (now ${CUR_USER:-<unset>})"
    say "  6) reinstall script + LaunchAgent, and re-request volume permission"
    say "  a) all of the above"
    say "  q) quit without changing anything"
    printf 'Choice [a]: '
    read -r sel || true
    sel="${sel:-a}"
    case "$sel" in
        q|Q|quit|QUIT) say "Nothing changed."; pause_if_double_clicked; exit 0 ;;
    esac
    DO_DEVICE=0; DO_URLS=0; DO_LOGIN=0; DO_SONGS=0; DO_PLAYLIST=0; DO_REFRESH=0
    case "$sel" in
        a|A|all|ALL|\*)
            DO_DEVICE=1; DO_URLS=1; DO_LOGIN=1; DO_SONGS=1; DO_PLAYLIST=1; DO_REFRESH=1 ;;
        *)
            for t in $(printf '%s' "$sel" | tr ',' ' '); do
                case "$t" in
                    1) DO_SONGS=1 ;;
                    2) DO_PLAYLIST=1 ;;
                    3) DO_URLS=1 ;;
                    4) DO_DEVICE=1 ;;
                    5) DO_LOGIN=1 ;;
                    6) DO_REFRESH=1 ;;
                    *) warn "ignoring unrecognised choice: '$t'" ;;
                esac
            done ;;
    esac
    if [ $((DO_DEVICE + DO_URLS + DO_LOGIN + DO_SONGS + DO_PLAYLIST + DO_REFRESH)) -eq 0 ]; then
        say "Nothing selected - no changes made."
        pause_if_double_clicked
        exit 0
    fi
    # Never leave the config without a password.
    if [ -z "$CUR_PASS" ]; then
        warn "no stored password found, so the login will be asked for as well"
        DO_LOGIN=1
    fi
    log ""
    log "--- what the user chose to update ---"
    log "selection       : $sel"
    log "device=$DO_DEVICE urls=$DO_URLS login=$DO_LOGIN songs=$DO_SONGS playlist=$DO_PLAYLIST refresh=$DO_REFRESH"
    say ""
fi

# ------------------------------------------------------- ask for the settings
# Every question is a step. `back` returns to the previous one, Ctrl-C cancels, and
# each answer lives in its own variable, so stepping back never costs a later answer.
#
# The server and the login are asked for first, because once they are known the
# check (and playlist list fetch) can run in the background while the rest is answered.

say "Escape or Up goes back a question, Down moves forward to one you have already"
say "answered, and Ctrl-C cancels. Backspace works, and a URL can be pasted."
say ""
say "The Navidrome server and login come first, so the connection and playlist"
say "list can be fetched while the remaining questions are asked."
say ""

DEVICE_NAME="$CUR_DEVICE"
ND_URLS="$CUR_URLS"
ND_USER="$CUR_USER"
ND_PASS="$CUR_PASS"
SONG_COUNT="${CUR_SONGS:-50}"
PLAYLIST_ID="$CUR_PL_ID"
PLAYLIST_NAME="$CUR_PL_NAME"

# Keep credentials + device + songs before playlist so URL/login verification
# and background playlist fetching finish before the playlist picker opens.
STEPS=()
[ "$DO_URLS" = 1 ] && STEPS+=("urls")
[ "$DO_LOGIN" = 1 ] && STEPS+=("username")
[ "$DO_LOGIN" = 1 ] && STEPS+=("password")
[ "$DO_DEVICE" = 1 ] && STEPS+=("device")
[ "$DO_SONGS" = 1 ] && STEPS+=("songs")
[ "$DO_PLAYLIST" = 1 ] && STEPS+=("playlist")

STEP_INDEX=0
MAX_REACHED=-1
# When the check sends the user back to fix a URL or a login, this is the step to
# carry on from once the fix is answered. Everything after it is left alone, so
# fixing a URL does not re-ask the login and the device and song count are not
# asked a second time.
RESUME_AT=""
CHECKS_DONE=0
SERVER_ONLINE=0
PLAYLISTS_CACHE=""

# Down should only walk forward over questions already answered.
step_has_value() {
    case "$1" in
        device)   [ -n "$DEVICE_NAME" ] ;;
        urls)     [ -n "$ND_URLS" ] ;;
        username) [ -n "$ND_USER" ] ;;
        password) [ -n "$ND_PASS" ] ;;
        songs)    [ -n "$SONG_COUNT" ] ;;
        playlist) return 0 ;;
        *)        return 0 ;;
    esac
}

step_index_of() {
    local want="$1" k=0 s
    for s in "${STEPS[@]}"; do
        if [ "$s" = "$want" ]; then STEP_INDEX="$k"; return 0; fi
        k=$((k + 1))
    done
    STEPS+=("$want")
    STEP_INDEX=$((${#STEPS[@]} - 1))
    return 0
}

ask_device() {
    say ""
    say "--- Which device should be filled? ---"
    say "The name the player mounts as, the folder under /Volumes."
    local v rc
    while :; do
        v="$(choose_volume "$DEVICE_NAME")"; rc=$?
        [ "$rc" -eq 0 ] || return "$rc"
        if [ -n "$v" ]; then DEVICE_NAME="$v"; break; fi
        warn "a device name is required."
    done
    say "  -> /Volumes/$DEVICE_NAME"
    return 0
}

ask_urls() {
    say ""
    say "--- Navidrome URL(s) ---"
    say "Space-separated, tried in order. Put the fastest first, then a remote one."
    local rc
    while :; do
        read_step_raw "URL(s)${ND_URLS:+ [$ND_URLS]}" "$ND_URLS"; rc=$?
        [ "$rc" -eq 0 ] || return "$rc"
        ND_URLS="$(printf '%s' "$STEP_VALUE" | tr ',' ' ')"
        if [ -n "$ND_URLS" ]; then break; fi
        warn "at least one URL is required."
    done
    say "  -> will try: $ND_URLS"
    return 0
}

# The username and the password are separate steps so that noticing a typo in the
# username at the password prompt is one Escape away from fixing it.
ask_username() {
    say ""
    say "--- Navidrome username ---"
    say "Your Navidrome account, which need not match your macOS account."
    local rc
    while :; do
        read_step_raw "Username${ND_USER:+ [$ND_USER]}" "$ND_USER"; rc=$?
        [ "$rc" -eq 0 ] || return "$rc"
        if [ -n "$STEP_VALUE" ]; then ND_USER="$STEP_VALUE"; break; fi
        warn "a Navidrome username is required."
    done
    return 0
}

ask_password() {
    say ""
    say "--- Navidrome password ---"
    local rc
    if [ -n "$ND_PASS" ]; then
        read_step_raw "Keep the password already set? [Y/n]" "Y"; rc=$?
        [ "$rc" -eq 0 ] || return "$rc"
        case "$STEP_VALUE" in [Nn]*) ND_PASS="" ;; *) return 0 ;; esac
    fi
    while :; do
        read_secret "Password for $ND_USER (not echoed, will be checked)"; rc=$?
        [ "$rc" -eq 0 ] || return "$rc"
        if [ -n "$SECRET_VALUE" ]; then ND_PASS="$SECRET_VALUE"; fi
        [ -n "$ND_PASS" ] || warn "a password is required."
        [ -n "$ND_PASS" ] && break
    done
    return 0
}

ask_songs() {
    say ""
    say "--- Songs per fill ---"
    local rc
    while :; do
        read_step_raw "How many songs per fill${SONG_COUNT:+ [$SONG_COUNT]}" "$SONG_COUNT"; rc=$?
        [ "$rc" -eq 0 ] || return "$rc"
        case "$STEP_VALUE" in
            ''|*[!0-9]*) warn "enter a whole number." ;;
            0)           warn "enter a number greater than zero." ;;
            *)           SONG_COUNT="$STEP_VALUE"; break ;;
        esac
    done
    say "  -> $SONG_COUNT songs per fill"
    return 0
}

# Fetch playlists synchronously when credentials were not re-checked (e.g. the
# user chose only "update playlist" on an existing install).
load_playlists_now() {
    local u tmp
    [ -n "$PLAYLISTS_CACHE" ] && [ -r "$PLAYLISTS_CACHE" ] && return 0
    [ -n "$ND_URLS" ] && [ -n "$ND_USER" ] && [ -n "$ND_PASS" ] || return 1
    tmp="$(mktemp "${TMPDIR:-/tmp}/shokz-playlists.XXXXXX" 2>/dev/null)" || return 1
    say "Fetching playlists from Navidrome..."
    for u in $ND_URLS; do
        u="${u%/}"
        [ -n "$u" ] || continue
        if fetch_playlists "$u" "$ND_USER" "$ND_PASS" 8 "$tmp"; then
            PLAYLISTS_CACHE="$tmp"
            SERVER_ONLINE=1
            return 0
        fi
    done
    rm -f "$tmp"
    SERVER_ONLINE=0
    return 1
}

ask_playlist() {
    local rc
    say ""
    say "--- Music source (playlist or all songs) ---"
    if [ "$SERVER_ONLINE" = 0 ] && [ "$CHECKS_DONE" = 0 ]; then
        load_playlists_now || true
    fi
    choose_playlist "${PLAYLISTS_CACHE:-}" "$PLAYLIST_ID" "$PLAYLIST_NAME" "$SERVER_ONLINE"; rc=$?
    [ "$rc" -eq 0 ] || return "$rc"
    PLAYLIST_ID="$CHOSEN_PLAYLIST_ID"
    PLAYLIST_NAME="$CHOSEN_PLAYLIST_NAME"
    if [ -n "$PLAYLIST_NAME" ]; then
        say "  -> playlist: $PLAYLIST_NAME${CHOSEN_PLAYLIST_COUNT:+ ($CHOSEN_PLAYLIST_COUNT songs)}"
    elif [ -n "$PLAYLIST_ID" ]; then
        say "  -> playlist id: $PLAYLIST_ID"
    else
        say "  -> all songs (random)"
    fi
    return 0
}

# For the "go back and fix it?" questions, Up means go back and Down means carry on,
# which matches what those keys do everywhere else. 0 = go back, 1 = carry on.
ask_fix_it() {
    local prompt="$1" rc
    read_step_raw "$prompt [Y/n]" "Y"; rc=$?
    case "$rc" in
        1) return 0 ;;
        3) return 1 ;;
        2) return 2 ;;
    esac
    case "$STEP_VALUE" in [Yy]*) return 0 ;; *) return 1 ;; esac
}

# Check every URL. The checks are started as soon as the credentials are known -
# which is why the server and login are asked for first - and they run in the
# background while the device and song-count questions are answered. Each check
# appends its own detail to the install log and leaves only its verdict in a file,
# so nothing lands on the terminal in the middle of a prompt.
#
# start_checks begins them; run_checks collects, reports and offers the fixes.
# Returns 0 to carry on, 3 to go back to the login, 4 to go back to the URL list,
# 5 to abandon.
CHECK_ATTEMPT=0
CHECK_DIR=""
CHECK_PIDS=""

_checks_wanted() {
    [ "$DO_URLS" = 1 ] || [ "$DO_LOGIN" = 1 ]
}

stop_checks() {
    local pid
    for pid in $CHECK_PIDS; do kill "$pid" 2>/dev/null || true; done
    for pid in $CHECK_PIDS; do wait "$pid" 2>/dev/null || true; done
    CHECK_PIDS=""
    if [ -n "$CHECK_DIR" ]; then rm -rf "$CHECK_DIR"; fi
    CHECK_DIR=""
    return 0
}

cleanup_playlists_cache() {
    if [ -n "$PLAYLISTS_CACHE" ]; then rm -f "$PLAYLISTS_CACHE"; fi
    PLAYLISTS_CACHE=""
    return 0
}

start_checks() {
    _checks_wanted || return 0
    stop_checks
    cleanup_playlists_cache
    CHECKS_DONE=0
    SERVER_ONLINE=0
    CHECK_ATTEMPT=$((CHECK_ATTEMPT + 1))
    CHECK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/shokz-checks.XXXXXX" 2>/dev/null)"
    [ -n "$CHECK_DIR" ] || return 0

    log ""
    log "--- settings gathered, check attempt $CHECK_ATTEMPT, started in the background ---"
    log "device          : $DEVICE_NAME"
    log "urls            : $ND_URLS"
    log "username        : $ND_USER"
    log "password        : $([ -n "${ND_PASS:-}" ] && echo 'set, never logged' || echo MISSING)"
    log "songs per fill  : $SONG_COUNT"

    local i=0 u
    for u in $ND_URLS; do
        u="${u%/}"
        (
            st="$(diag_url "$u" "$ND_USER" "$ND_PASS" 8 2>/dev/null)"
            printf '%s' "$st" > "$CHECK_DIR/$i.status"
            if [ "$st" = "ok" ]; then
                fetch_playlists "$u" "$ND_USER" "$ND_PASS" 8 "$CHECK_DIR/$i.playlists.tsv" 2>/dev/null || true
            fi
        ) &
        CHECK_PIDS="$CHECK_PIDS $!"
        i=$((i + 1))
    done
    return 0
}

# Start the checks once the last of the credential questions has been answered, so
# the work overlaps the questions that follow rather than delaying them.
start_checks_after() {  # $1 = the step just answered, $2 = index of the next step
    local done_step="$1" nxt="${2:-}"
    case "$done_step" in urls|username|password) ;; *) return 0 ;; esac
    case "${STEPS[$nxt]:-}" in urls|username|password) return 0 ;; esac
    start_checks
}

run_checks() {
    local n_total=0 n_ok=0 n_reach=0 dead="" u st rc i pid waiting=0

    if ! _checks_wanted && [ "$INSTALLED" = 1 ]; then
        if [ "$DO_PLAYLIST" = 0 ]; then
            say ""
            say "Settings changed only - no server check needed (credentials unchanged)."
            say ""
        fi
        CHECKS_DONE=1
        return 0
    fi

    if [ "$CHECK_ATTEMPT" -gt 20 ]; then
        warn "20 rounds without a working URL. Stopping so this cannot loop forever."
        return 5
    fi
    [ -n "$CHECK_DIR" ] || start_checks

    # Say so rather than going quiet if the questions finished first.
    for pid in $CHECK_PIDS; do
        kill -0 "$pid" 2>/dev/null && waiting=1
    done
    say ""
    say "--- Checking every configured URL ---"
    if [ "$waiting" = 1 ]; then
        say "  the background check has not finished; waiting for it"
    fi
    for pid in $CHECK_PIDS; do wait "$pid" 2>/dev/null; done

    cleanup_playlists_cache
    SERVER_ONLINE=0
    i=0
    for u in $ND_URLS; do
        u="${u%/}"
        n_total=$((n_total + 1))
        st=""
        [ -f "$CHECK_DIR/$i.status" ] && st="$(cat "$CHECK_DIR/$i.status" 2>/dev/null)"
        log "    verdict      : ${st:-no answer}   ($u)"
        if [ -z "$st" ]; then
            say "  no answer : $u"
            dead="$dead $u"
        elif [ "$st" = "ok" ]; then
            say "  ok        : $u (authenticated)"
            n_ok=$((n_ok + 1)); n_reach=$((n_reach + 1))
            SERVER_ONLINE=1
            if [ -z "$PLAYLISTS_CACHE" ] && [ -f "$CHECK_DIR/$i.playlists.tsv" ]; then
                PLAYLISTS_CACHE="$(mktemp "${TMPDIR:-/tmp}/shokz-playlists.XXXXXX" 2>/dev/null)"
                [ -n "$PLAYLISTS_CACHE" ] && cp "$CHECK_DIR/$i.playlists.tsv" "$PLAYLISTS_CACHE"
            fi
        else
            say "  rejected  : $u (Subsonic status='$st')"
            n_reach=$((n_reach + 1))
        fi
        i=$((i + 1))
    done
    say "  ${n_ok} of ${n_total} authenticated."
    stop_checks

    if [ "$n_ok" -gt 0 ] && [ -z "$dead" ]; then CHECKS_DONE=1; return 0; fi

    if [ "$n_ok" -gt 0 ]; then
        # Something works but part of the list does not, and a broken fallback is
        # only discovered on the day the working URL goes away.
        warn "these URLs did not answer:${dead}"
        ask_fix_it "Go back and edit the URL list?"; rc=$?
        [ "$rc" -eq 2 ] && return 2
        [ "$rc" -eq 0 ] && return 4
        CHECKS_DONE=1
        return 0
    fi

    if [ "$n_reach" -gt 0 ]; then
        warn "a server answered, so the addresses are right, but it rejected that login."
        ask_fix_it "Go back and fix the login?"; rc=$?
        [ "$rc" -eq 2 ] && return 2
        [ "$rc" -eq 0 ] && return 3
    else
        warn "no configured URL answered:${ND_URLS}"
        ask_fix_it "Go back and edit the URL list?"; rc=$?
        [ "$rc" -eq 2 ] && return 2
        [ "$rc" -eq 0 ] && return 4
    fi

    read_step_raw "Install anyway, to fix it later? [y/N]" "N"; rc=$?
    case "$rc" in 1|3) rc=0 ;; esac
    [ "$rc" -eq 0 ] || return 2
    case "$STEP_VALUE" in [Yy]*) CHECKS_DONE=1; return 0 ;; *) return 5 ;; esac
}

handle_check_rc() {  # $1 = rc from run_checks, $2 = resume index if fixing
    local crc="$1" back_to="$2"
    case "$crc" in
        0) return 0 ;;
        2) say ""
           say "Cancelled. Nothing was changed."
           pause_if_double_clicked
           exit 0 ;;
        3) step_index_of username; i="$STEP_INDEX"
           step_index_of password; RESUME_AT=$((STEP_INDEX + 1))
           RESUME_TARGET="$back_to"
           return 1 ;;
        4) step_index_of urls;  i="$STEP_INDEX"
           RESUME_AT=$((STEP_INDEX + 1))
           RESUME_TARGET="$back_to"
           return 1 ;;
        5) say ""
           say "Aborted at your request. Nothing was changed."
           pause_if_double_clicked
           exit 0 ;;
        *) return 0 ;;
    esac
}

i=0
rc=0
RESUME_TARGET=""
while :; do
    while [ "$i" -lt "${#STEPS[@]}" ]; do
        # Run credential/URL checks before opening the playlist picker so a wrong
        # URL or password is caught first and playlists are ready to autocomplete.
        if [ "${STEPS[$i]}" = "playlist" ] && [ "$CHECKS_DONE" = 0 ] && _checks_wanted; then
            run_checks; rc=$?
            if ! handle_check_rc "$rc" "$i"; then
                continue
            fi
        fi

        # Re-answering any credential question invalidates a check already running,
        # so drop it; it restarts when the credentials are complete again.
        case "${STEPS[$i]}" in
            urls|username|password) stop_checks; CHECKS_DONE=0 ;;
        esac
        case "${STEPS[$i]}" in
            device)   ask_device;   rc=$? ;;
            urls)     ask_urls;     rc=$? ;;
            username) ask_username; rc=$? ;;
            password) ask_password; rc=$? ;;
            songs)    ask_songs;    rc=$? ;;
            playlist) ask_playlist; rc=$? ;;
            *)        rc=0 ;;
        esac
        if [ "$rc" -eq 0 ]; then
            [ "$i" -gt "$MAX_REACHED" ] && MAX_REACHED="$i"
            start_checks_after "${STEPS[$i]}" "$((i + 1))"
            i=$((i + 1))
            # Straight back to the check the user came from, rather than through
            # questions whose answers have not changed.
            if [ -n "$RESUME_AT" ] && [ "$i" -ge "$RESUME_AT" ]; then
                RESUME_AT=""
                if [ -n "$RESUME_TARGET" ]; then
                    i="$RESUME_TARGET"
                    RESUME_TARGET=""
                else
                    i="${#STEPS[@]}"
                fi
            fi
        elif [ "$rc" -eq 1 ]; then
            if [ "$i" -gt 0 ]; then
                i=$((i - 1))
            else
                say "  this is the first question, so there is nothing to go back to"
            fi
        elif [ "$rc" -eq 3 ]; then
            if [ "$i" -lt "$MAX_REACHED" ] || step_has_value "${STEPS[$i]}"; then
                i=$((i + 1))
            else
                say "  no later question has been answered yet"
            fi
        else
            say ""
            say "Cancelled. Nothing was changed."
            pause_if_double_clicked
            exit 0
        fi
    done

    if [ "$CHECKS_DONE" = 0 ]; then
        run_checks; rc=$?
        if ! handle_check_rc "$rc" ""; then
            continue
        fi
    fi
    break
done
cleanup_playlists_cache
say ""

# ------------------------------------------------------------- write config
mkdir -p "$CONFIG_DIR"
umask 077
cat > "$CONFIG" <<EOF
# $APP_NAME configuration.  Updated $(date '+%Y-%m-%d %H:%M').
# Contains a credential - keep it mode 600 and do NOT commit it to git.

# The player's volume name, i.e. the folder under /Volumes
DEVICE_NAME="$(sh_escape_dq "$DEVICE_NAME")"

# Navidrome base URL(s), tried in order until one answers
ND_URLS="$(sh_escape_dq "$ND_URLS")"

ND_USER="$(sh_escape_dq "$ND_USER")"
ND_PASS="$(sh_escape_dq "$ND_PASS")"

SONG_COUNT=$SONG_COUNT
PLAYLIST_ID="$(sh_escape_dq "$PLAYLIST_ID")"
PLAYLIST_NAME="$(sh_escape_dq "$PLAYLIST_NAME")"
CONNECT_TIMEOUT=8
EOF
chmod 600 "$CONFIG"
say "config written: $CONFIG (mode 600)"

log ""
log "--- config written, password redacted ---"
while IFS= read -r _ln; do log "  $_ln"; done < "$CONFIG"
log "permissions     : $(stat -f '%Sp' "$CONFIG" 2>/dev/null)"

script_needs_update() {
    [ -x "$SCRIPT_DEST" ] || return 0
    ! diff -q <(tail -n +2 ./bin/auto_fill_shokz.sh) <(tail -n +2 "$SCRIPT_DEST") >/dev/null 2>&1
}

# ---------------------------------------- install / refresh the script + agent
if [ "$DO_REFRESH" = 1 ] || [ "$INSTALLED" = 0 ]; then
    say ""
    say "--- Shell for the background job ---"
    ensure_non_platform_shell
    INTERP="$BREW_BASH"
    say "  using $INTERP (not a platform binary, so macOS can grant it access)"
    log "interpreter     : $INTERP"
    log "  codesign      : $(codesign -dvvv "$INTERP" 2>&1 | awk -F= '/^Identifier=/{print $2; exit}')"
    if codesign -dvvv "$INTERP" 2>&1 | grep -qi 'Platform identifier'; then
        log "  PLATFORM BINARY: yes, which TCC can never grant. This is a bug"
    else
        log "  platform binary: no, so macOS can prompt for it"
    fi

    mkdir -p "$SUPPORT/bin"
    cp ./bin/auto_fill_shokz.sh "$SCRIPT_DEST"
    # Point the installed copy's shebang at the interpreter actually resolved on
    # this machine, so it stays correct on Intel Macs where brew lives in /usr/local.
    sed -i '' "1s|.*|#!$INTERP|" "$SCRIPT_DEST"
    chmod 755 "$SCRIPT_DEST"
    say "  installed script: $SCRIPT_DEST"

    # ~/Library/LaunchAgents may not exist in a fresh user account.
    mkdir -p "$(dirname "$PLIST_DEST")"
    cat > "$PLIST_DEST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>$INTERP</string>
		<string>$SCRIPT_DEST</string>
	</array>
	<key>WatchPaths</key>
	<array>
		<string>/Volumes</string>
	</array>
	<key>StandardOutPath</key>
	<string>$SUPPORT/launchd.out.log</string>
	<key>StandardErrorPath</key>
	<string>$SUPPORT/launchd.err.log</string>
</dict>
</plist>
EOF
    plutil -lint "$PLIST_DEST" >/dev/null || die "generated plist is malformed"
    chmod 644 "$PLIST_DEST"
    say "  wrote $PLIST_DEST"

    log ""
    log "--- LaunchAgent written ---"
    log "path            : $PLIST_DEST"
    while IFS= read -r _ln; do log "  $_ln"; done < "$PLIST_DEST"
    log "lint            : $(plutil -lint "$PLIST_DEST" 2>&1)"
    log "permissions     : $(stat -f '%Sp' "$PLIST_DEST" 2>/dev/null)"
    log "script sha256   : $(shasum -a 256 "$SCRIPT_DEST" 2>/dev/null | awk '{print $1}')"
    log "script shebang  : $(head -1 "$SCRIPT_DEST" 2>/dev/null)"


    launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$PLIST_DEST" 2>/dev/null \
        || launchctl load "$PLIST_DEST" 2>/dev/null || true
    sleep 2
    log ""
    log "--- loading the agent ---"
    log "bootout then bootstrap gui/$(id -u) $PLIST_DEST"

    if launchctl list "$LABEL" >/dev/null 2>&1; then
        say "  agent loaded: $LABEL"
    log "  loaded        : yes"
    log "  launchctl list: $(launchctl list "$LABEL" 2>&1 | tr '\n' ' ')"
    else
        warn "agent does not appear in launchctl; check: launchctl list | grep shokz"
    log "  loaded        : NO, not present in launchctl"
    log "  launchctl list: $(launchctl list "$LABEL" 2>&1 | tr '\n' ' ')"
    fi

    # ------------------------------------------------- permission probe
    say ""
    say "--- Removable-volume permission ---"
    say "macOS may ask once to allow access to removable volumes; click Allow."
    PROBE_LABEL="$LABEL.probe"
    PROBE_PLIST="$HOME/Library/LaunchAgents/$PROBE_LABEL.plist"
    PROBE_LOG="/tmp/shokz-auto-fill-probe.log"
    cat > "$PROBE_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$PROBE_LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>$INTERP</string>
		<string>-c</string>
		<string>if mkdir -p "/Volumes/$DEVICE_NAME/.shokz_probe" 2>/dev/null; then echo OK; rmdir "/Volumes/$DEVICE_NAME/.shokz_probe"; else echo DENIED; fi</string>
	</array>
	<key>RunAtLoad</key><true/>
	<key>StandardOutPath</key><string>$PROBE_LOG</string>
	<key>StandardErrorPath</key><string>$PROBE_LOG</string>
</dict>
</plist>
EOF
    if [ -d "/Volumes/$DEVICE_NAME" ]; then
        rm -f "$PROBE_LOG"
        launchctl bootout "gui/$(id -u)/$PROBE_LABEL" 2>/dev/null || true
        launchctl bootstrap "gui/$(id -u)" "$PROBE_PLIST" 2>/dev/null || true
        i=0
        while [ $i -lt 20 ]; do
            sleep 3
            grep -qE 'OK|DENIED' "$PROBE_LOG" 2>/dev/null && break
            i=$((i + 1))
        done
        RESULT="$(grep -oE 'OK|DENIED' "$PROBE_LOG" 2>/dev/null | head -1)"
        log ""
        log "--- permission probe ---"
        log "probe label     : $PROBE_LABEL"
        log "probe plist     : $PROBE_PLIST"
        log "probe log       : $PROBE_LOG"
        log "probe output    : $(cat "$PROBE_LOG" 2>/dev/null | tr '\n' ' ')"
        log "probe result    : ${RESULT:-<no answer within 60s>}"
        launchctl bootout "gui/$(id -u)/$PROBE_LABEL" 2>/dev/null || true
        rm -f "$PROBE_PLIST"
        case "${RESULT:-}" in
            OK)     say "  permission OK - the job can write to the device" ;;
            DENIED) warn "permission DENIED. Allow the dialog, or add to System Settings >"
                    warn "Privacy & Security > Full Disk Access:  $INTERP"
                    warn "then re-run this installer." ;;
            *)      warn "no answer within 60s - a permission dialog is probably waiting."
                    warn "Allow it, or add to Full Disk Access:  $INTERP" ;;
        esac
    else
        say "  device not mounted, so permission cannot be probed now."
        say "  It will be requested the first time the device is plugged in - allow it."
        rm -f "$PROBE_PLIST" 2>/dev/null || true
    fi
else
    if script_needs_update; then
        say ""
        INTERP="$BREW_BASH"
        if [ -r "$SCRIPT_DEST" ]; then
            _cur_shebang=$(head -1 "$SCRIPT_DEST" 2>/dev/null | sed 's/^#!//')
            [ -x "$_cur_shebang" ] && INTERP="$_cur_shebang"
        fi
        mkdir -p "$SUPPORT/bin"
        cp ./bin/auto_fill_shokz.sh "$SCRIPT_DEST"
        sed -i '' "1s|.*|#!$INTERP|" "$SCRIPT_DEST"
        chmod 755 "$SCRIPT_DEST"
        say "updated fill script to latest version: $SCRIPT_DEST"
        say "(LaunchAgent and volume permission left as-is)"
        log "updated script  : $SCRIPT_DEST sha256=$(shasum -a 256 "$SCRIPT_DEST" 2>/dev/null | awk '{print $1}')"
    else
        say ""
        say "script and agent left as-is (settings are read from the config at run time)"
    fi
fi

say ""
say "=== Done ==="
say "Config   : $CONFIG"
say "  device     : $DEVICE_NAME"
say "  url(s)     : $ND_URLS"
say "  login      : $ND_USER"
say "  source     : $(format_source "$PLAYLIST_ID" "$PLAYLIST_NAME")"
say "  songs/fill : $SONG_COUNT"
say "Agent    : $LABEL"
say "Log      : ${SHOKZ_LOG:-<none>}"
say "Job log  : /tmp/shokz-auto-fill.log"
say ""
say "To test now:  launchctl kickstart -k gui/$(id -u)/$LABEL"
pause_if_double_clicked
