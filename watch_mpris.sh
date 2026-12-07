#!/usr/bin/env bash
# Follow MPRIS track changes, synchronize counts, and keep per-player snapshots.

set -uo pipefail
umask 077

die() { printf 'Error: %s\n' "$*" >&2; exit 1; }
warn() { printf 'Warning: %s\n' "$*" >&2; }

usage() {
    cat <<'EOF'
Usage: watch_mpris.sh [--loud]

Follow MPRIS track changes, record each player's latest track in logs/, and
synchronize local MP3 playcounts. With --loud, print track changes and the
synchronizer's output to stdout. Without it, only errors and warnings print.
EOF
}

loud=false
while (( $# > 0 )); do
    case "$1" in
        --loud) loud=true ;;
        -h|--help) usage; exit 0 ;;
        *) die "Unknown option: $1 (use --help for usage)" ;;
    esac
    shift
done

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd) || exit 1
config_file="$script_dir/sync_one_playcount.env"
[[ -f "$config_file" ]] || die "Missing $config_file"
# shellcheck source=sync_one_playcount.env.example
source "$config_file"
: "${MPD_HOST:=localhost}"
: "${NOTRACK:=}"
[[ -n "${MUSIC_DIR:-}" ]] || die 'MUSIC_DIR is not set'
music_dir=$(realpath -e -- "$MUSIC_DIR") || die 'MUSIC_DIR does not exist'
[[ -d "$music_dir" ]] || die 'MUSIC_DIR is not a directory'

for command_name in playerctl python3 realpath mktemp cut setsid; do
    command -v "$command_name" >/dev/null 2>&1 || die "Required command missing: $command_name"
done
[[ -f "$script_dir/sync_one_playcount.sh" ]] || die 'sync_one_playcount.sh is missing'

logs_dir="$script_dir/logs"
mkdir -p -- "$logs_dir" || die 'Could not create logs directory'

# NOTRACK is a comma-separated list of case-insensitive glob fragments.
# Surrounding * makes a bare name match instance names as well.
IFS=, read -r -a excluded_patterns <<< "$NOTRACK"
ignored_player() {
    local player=${1,,} pattern
    for pattern in "${excluded_patterns[@]}"; do
        pattern=${pattern//[[:space:]]/}
        [[ -n "$pattern" ]] || continue
        pattern=${pattern,,}
        [[ "$player" == *${pattern}* ]] && return 0
    done
    return 1
}

metadata_value() {
    playerctl --player="$1" metadata --format "$2" 2>/dev/null || true
}

# Only local file URLs become paths. Python's URL parser handles percent-encoded
# spaces and non-ASCII filenames without interpreting shell escapes.
file_from_url() {
    python3 -c '
import sys
from urllib.parse import urlsplit, unquote
url = urlsplit(sys.argv[1])
if url.scheme == "file" and url.netloc in ("", "localhost"):
    sys.stdout.write(unquote(url.path))
' "$1"
}

clean_field() {
    local value=$1
    value=${value//$'\t'/ }
    value=${value//$'\n'/ }
    value=${value//$'\r'/ }
    value=${value//$'\x1f'/ }
    printf '%s' "$value"
}
encode_log_path() {
    local value=$1
    value=${value//%/%25}
    value=${value//$'\t'/%09}
    value=${value//$'\n'/%0A}
    value=${value//$'\r'/%0D}
    value=${value//$'\x1f'/%1F}
    printf '%s' "$value"
}

# Atomic rename prevents readers from seeing half-written TSV records.
write_record() {
    local destination=$1 tmp
    shift
    tmp=$(mktemp "$logs_dir/.record.XXXXXX") || return 1
    if ! printf '%s\t%s\t%s\t%s\t%s\t%s' "${@:1:6}" > "$tmp"; then
        rm -f -- "$tmp"
        return 1
    fi
    shift 6
    while (( $# > 0 )); do
        printf '\t%s' "$1" >> "$tmp" || { rm -f -- "$tmp"; return 1; }
        shift
    done
    printf '\n' >> "$tmp" || { rm -f -- "$tmp"; return 1; }
    mv -f -- "$tmp" "$destination" || { rm -f -- "$tmp"; return 1; }
}

skip_mpd=()
if ! command -v mpc >/dev/null 2>&1 ||
   ! mpc --host "$MPD_HOST" version >/dev/null 2>&1; then
    skip_mpd=(--skip-mpd)
fi

# Player name, status, track ID, and URL are safe to frame with ASCII unit
# separators. URL changes can arrive after a track ID, so include both in the
# followed format. Artist and album fields are queried after the event.
separator=$'\x1f'
follow_format="{{playerName}}${separator}{{status}}${separator}{{mpris:trackid}}${separator}{{xesam:url}}"
follow_pid=''
fifo_dir=''
fifo_path=''
stop_follower() {
    trap - INT TERM EXIT
    [[ -z "$follow_pid" ]] || kill -TERM -- "-$follow_pid" 2>/dev/null ||
        { [[ -z "$follow_pid" ]] || kill "$follow_pid" 2>/dev/null || true; }
    [[ -z "$follow_pid" ]] || wait "$follow_pid" 2>/dev/null || true
    [[ -z "$fifo_dir" ]] || rm -rf -- "$fifo_dir"
}
trap 'exit 130' INT
trap 'exit 143' TERM
trap stop_follower EXIT

fifo_dir=$(mktemp -d "${TMPDIR:-/tmp}/watch-mpris.XXXXXX") || die 'Could not create a temporary directory for playerctl output'
fifo_path="$fifo_dir/events"
mkfifo -- "$fifo_path" || die 'Could not create a playerctl event pipe'
# Start setsid as a direct background job. Its PID is the process-group ID,
# so cleanup can terminate playerctl and any children in the same group.
setsid --wait playerctl --all-players --follow metadata --format "$follow_format" >"$fifo_path" &
follow_pid=$!
while IFS="$separator" read -r player status track_id uri; do
    [[ "$status" == Playing && -n "$track_id" ]] || continue
    [[ "$player" =~ ^[A-Za-z0-9_.-]+$ && "$player" != . &&
       "$player" != .. && "$player" != nowplaying ]] || continue
    ignored_player "$player" && continue

    uri=$(clean_field "$uri")
    state_file="$logs_dir/$player"
    if [[ -f "$state_file" ]]; then
        previous_key=$(cut -f7,8 -- "$state_file")
        [[ "$previous_key" == "$track_id"$'\t'"$uri" ]] && continue
    fi

    artist=$(clean_field "$(metadata_value "$player" '{{xesam:artist}}')")
    album_artist=$(clean_field "$(metadata_value "$player" '{{xesam:albumArtist}}')")
    title=$(clean_field "$(metadata_value "$player" '{{xesam:title}}')")
    album=$(clean_field "$(metadata_value "$player" '{{xesam:album}}')")
    filepath=$(file_from_url "$uri") || filepath=''
    if [[ -n "$filepath" ]]; then
        filepath=$(realpath -e -- "$filepath" 2>/dev/null) || filepath=''
    fi
    raw_filepath=$filepath
    filepath=$(encode_log_path "$raw_filepath")

    # Metadata queries can take time. Do not let an older
    # queued event overwrite nowplaying after this player has changed tracks.
    current_state=$(metadata_value "$player" \
        "{{status}}${separator}{{mpris:trackid}}${separator}{{xesam:url}}")
    [[ "$current_state" == "${status}${separator}${track_id}${separator}${uri}" ]] || continue

    # The first six columns are identical in both files. State files append
    # track ID and source URL for persistent duplicate detection.
    fields=("$artist" "$album_artist" "$title" "$album" '' "$filepath")
    write_record "$logs_dir/nowplaying" "${fields[@]}" "$player" ||
        { warn 'Could not update logs/nowplaying'; continue; }
    write_record "$state_file" "${fields[@]}" "$track_id" "$uri" ||
        { warn "Could not update $state_file"; continue; }
    if [[ "$loud" == true ]]; then
        printf 'Now playing [%s]: %s — %s' "$player" "$artist" "$title"
        [[ -z "$filepath" ]] || printf ' (%s)' "$filepath"
        printf '\n'
    fi

    [[ "$raw_filepath" == "$music_dir/"* && "${raw_filepath,,}" == *.mp3 ]] || continue
    sync_output=$(bash "$script_dir/sync_one_playcount.sh" --increment --auto \
        "${skip_mpd[@]}" -- "$raw_filepath" 2>&1)
    sync_status=$?
    if [[ "$loud" == true && -n "$sync_output" ]]; then
        printf '%s\n' "$sync_output"
    fi
    highest=''
    target=''
    while IFS= read -r line; do
        if [[ "$line" =~ ^Highest:\ ([0-9]+)\ \(from\  ]]; then
            highest=${BASH_REMATCH[1]}
        elif [[ "$line" =~ ^Auto\ mode:\ synchronizing\ to\ ([0-9]+)\. ]]; then
            target=${BASH_REMATCH[1]}
        fi
    done <<< "$sync_output"
    if (( sync_status == 0 )) && [[ -n "$target" ]]; then
        highest=$target
    elif (( sync_status != 0 )); then
        warn "Could not synchronize playcounts for $player"
        # A partial write may have raised one destination. Read again so the
        # snapshot reflects the highest value actually available afterward.
        if report=$(bash "$script_dir/sync_one_playcount.sh" --report-only \
            "${skip_mpd[@]}" -- "$raw_filepath" 2>&1); then
            while IFS= read -r line; do
                if [[ "$line" =~ ^Highest:\ ([0-9]+)\ \(from\  ]]; then
                    highest=${BASH_REMATCH[1]}
                    break
                fi
            done <<< "$report"
        fi
    fi
    if [[ -n "$highest" ]]; then
        fields[4]=$highest
        write_record "$state_file" "${fields[@]}" "$track_id" "$uri" ||
            warn "Could not update $state_file"
        write_record "$logs_dir/nowplaying" "${fields[@]}" "$player" ||
            warn 'Could not update logs/nowplaying'
    fi
done < "$fifo_path"
wait "$follow_pid"
follow_pid=''
