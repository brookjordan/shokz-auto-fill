#!/usr/bin/env bash
#
# Tests for the fill script's track selection (random mode, playlist by ID,
# stale-ID name fallback, missing/empty playlist aborts, portable shuffling).
#
#     bash tests/fill.sh
#
# Like tests/lock.sh, this extracts the track-selection block directly from
# bin/auto_fill_shokz.sh so the tests cannot drift from what ships.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"
TESTS="$(cd "$(dirname "$0")" && pwd)"
SRC="$REPO/bin/auto_fill_shokz.sh"
W="$(mktemp -d)"
SRV_PID=""
PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: got [$2], wanted [$3]"; fi; }
has()   { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1: [$3] not found" ;; esac; }

cleanup() {
    [ -n "$SRV_PID" ] && kill "$SRV_PID" 2>/dev/null
    rm -rf "$W"
    return 0
}
trap cleanup EXIT INT TERM

sed -n '/^# ---* track selection ---/,/^# ---* end track selection ---/p' "$SRC" > "$W/select.sh"
if [ ! -s "$W/select.sh" ]; then
    echo "could not extract the track selection block from $SRC"
    exit 1
fi

PORT=18821
python3 "$TESTS/fake-subsonic.py" ok "$PORT" >/dev/null 2>&1 &
SRV_PID=$!
i=0
while [ "$i" -lt 50 ]; do
    if nc -z 127.0.0.1 "$PORT" >/dev/null 2>&1; then break; fi
    sleep 0.1
    i=$((i + 1))
done
if ! nc -z 127.0.0.1 "$PORT" >/dev/null 2>&1; then
    echo "could not start fake-subsonic.py on $PORT"
    exit 1
fi

run_select() {  # run_select <song_count> <playlist_id> <playlist_name>
    local count="$1" pid="$2" pname="$3"
    # shellcheck disable=SC2034
    (
        ND_URL="http://127.0.0.1:$PORT"
        ND_LABEL="$ND_URL"
        ND_USER="testuser"
        ND_PASS="testpass"
        CONNECT_TIMEOUT=5
        SONG_COUNT="$count"
        PLAYLIST_ID="$pid"
        PLAYLIST_NAME="$pname"
        SONG_IDS=""
        make_auth() {
            SALT="testsalt"
            TOKEN=$(printf '%s' "${ND_PASS}${SALT}" | md5)
        }
        abort() { echo "ABORT: $1"; exit 1; }
        # shellcheck source=/dev/null
        . "$W/select.sh"
        fetch_song_ids
        echo "===IDS==="
        printf '%s\n' "$SONG_IDS"
    )
}

echo "== random mode (no playlist configured) =="
out=$(run_select 4 "" "")
rc=$?
check "random mode exits 0" "$rc" "0"
ids=$(printf '%s\n' "$out" | sed '1,/^===IDS===$/d')
check "random mode returns 4 ids" "$(printf '%s\n' "$ids" | grep -c '^rnd-')" "4"

echo "== playlist mode by ID, capped to SONG_COUNT =="
out=$(run_select 5 "pl-gym-mot" "Gym Motivation - Rock, Metal & Indie")
rc=$?
check "playlist mode exits 0" "$rc" "0"
ids=$(printf '%s\n' "$out" | sed '1,/^===IDS===$/d')
check "playlist mode returns 5 gym ids" "$(printf '%s\n' "$ids" | grep -c '^gym-')" "5"
check "returned ids are unique" "$(printf '%s\n' "$ids" | sort -u | grep -c '^gym-')" "5"

echo "== playlist smaller than SONG_COUNT returns all tracks =="
out=$(run_select 50 "pl-pump" "pumpin'")
rc=$?
check "small playlist exits 0" "$rc" "0"
ids=$(printf '%s\n' "$out" | sed '1,/^===IDS===$/d')
check "small playlist returns all 5 tracks" "$(printf '%s\n' "$ids" | grep -c '^pump-')" "5"

echo "== stale PLAYLIST_ID falls back to case-insensitive PLAYLIST_NAME =="
out=$(run_select 4 "pl-deleted-old-id" "gym motivation - rock, metal & indie")
rc=$?
check "stale ID fallback exits 0" "$rc" "0"
has "logs name fallback" "$out" "looking up"
ids=$(printf '%s\n' "$out" | sed '1,/^===IDS===$/d')
check "fallback returns 4 gym ids" "$(printf '%s\n' "$ids" | grep -c '^gym-')" "4"

echo "== name-only config resolves via getPlaylists.view =="
out=$(run_select 3 "" "RUNNING")
rc=$?
check "name-only exits 0" "$rc" "0"
ids=$(printf '%s\n' "$out" | sed '1,/^===IDS===$/d')
check "name-only returns 3 run ids" "$(printf '%s\n' "$ids" | grep -c '^run-')" "3"

echo "== missing playlist aborts safely =="
out=$(run_select 5 "pl-gone" "Does Not Exist")
rc=$?
check "missing playlist exits 1" "$rc" "1"
has "missing playlist prints abort" "$out" "ABORT:"

echo "== empty playlist aborts safely =="
out=$(run_select 5 "pl-empty" "Empty List")
rc=$?
check "empty playlist exits 1" "$rc" "1"
has "empty playlist prints abort" "$out" "contains zero songs"

echo
echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
