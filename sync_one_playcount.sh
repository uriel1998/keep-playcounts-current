#!/usr/bin/env bash
# Compare playcounts from MPD, MP3 tags, and Last.fm, then optionally sync locally.
# The adjacent env file makes this script portable without the rest of music_data.

set -uo pipefail

usage() {
    cat <<'EOF'
Usage: sync_one_playcount.sh [-a|--auto] [--increment] [--skip-lastfm] [--skip-mpd] [MP3 filename or path]
       sync_one_playcount.sh [-a|--auto] [-j N] [-d DIR | -A] [--skip-lastfm] [--skip-mpd]
       sync_one_playcount.sh -h|--help

Compare playcounts for one MP3 in MPD's playCount sticker, the MP3's
FMPS_PLAYCOUNT and PLAYCOUNT ID3 tags, and Last.fm. Skipped sources are
excluded. Show each available value and the highest. Last.fm is read only.

Options:
  -a, --auto   Write the highest count to both MP3 tags and, unless skipped,
               the MPD sticker without asking. With --increment, a first play
               may start at 1; otherwise no count means nothing is written.
  --increment  For one song, add 1 to the highest count before writing unless
               the last player in logs/nowplaying matches NOINCREMENT. Start
               at 1 when no count exists and the player is not excluded.
               Requires a matching watcher record; unavailable in bulk mode.
  -d, --dir DIR  Process MP3 files recursively in a directory under MUSIC_DIR.
  -A, --all    Process every MP3 listed in the MPD library.
  -j, --jobs N  Run up to N songs concurrently in bulk mode. By default,
                use the available core count, capped at 8.
  --skip-lastfm  Do not call the Last.fm API. Useful for offline bulk runs.
  --skip-mpd  Do not read or write MPD stickers or contact MPD. Requires an
              explicit MP3 file or --dir; cannot be combined with --all.
  -h, --help   Show this help and exit.

With no filename, use the currently playing MPD song. A relative filename
is resolved under MUSIC_DIR; an absolute path must be inside MUSIC_DIR.
For one song, confirmation defaults to No. For bulk modes, the script asks
once whether to write all results; No still reports counts without writing.
Use --auto to write without a prompt. Bulk workers run in parallel, and
each song's output is printed as one block to keep results readable.

Configuration: sync_one_playcount.env next to this script. Copy
sync_one_playcount.env.example and set MUSIC_DIR, MPD_HOST,
LASTFM_API_KEY, and LASTFMUSERNAME. Keep the script and env file
together when moving them to another directory.

Required commands: mid3v2 and realpath; MPD modes also require mpc.
Directory mode also uses find.
Last.fm lookups also require exiftool, jq, and curl.

Examples:
  sync_one_playcount.sh
  sync_one_playcount.sh 'Artist/Album/song.mp3'
  sync_one_playcount.sh --auto 'Artist/Album/song.mp3'
  sync_one_playcount.sh --increment --auto 'Artist/Album/song.mp3'
  sync_one_playcount.sh --dir 'Artist/Album' --auto
  sync_one_playcount.sh --skip-mpd --dir 'Artist/Album' --auto
  sync_one_playcount.sh --all --skip-lastfm --jobs 4
EOF
}

die() { printf 'Error: %s\n' "$*" >&2; exit 1; }
warn() { printf 'Warning: %s\n' "$*" >&2; }

# Parse selectors before loading configuration so --help works even when the
# env file has not been installed. --auto controls writes; --report-only is the
# internal flag used by workers after a bulk default-No decision.
auto_sync=false
report_only=false
skip_lastfm=false
skip_mpd=false
increment=false
requested_file=''
requested_dir=''
selection_mode=single
jobs_override=''
while (( $# > 0 )); do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        -a|--auto) auto_sync=true ;;
        --report-only) report_only=true ;;
        --skip-lastfm) skip_lastfm=true ;;
        --skip-mpd) skip_mpd=true ;;
        --increment) increment=true ;;
        -A|--all)
            [[ "$selection_mode" == single ]] || die '--all and --dir cannot be combined'
            selection_mode=all
            ;;
        -d|--dir)
            [[ "$selection_mode" == single ]] || die '--all and --dir cannot be combined'
            (( $# >= 2 )) || die "$1 requires a directory"
            selection_mode=directory
            requested_dir=$2
            shift
            ;;
        -j|--jobs)
            (( $# >= 2 )) || die "$1 requires a positive number"
            jobs_override=$2
            shift
            ;;
        --)
            shift
            if (( $# > 1 )); then die 'Only one filename may be supplied'; fi
            if (( $# == 1 )); then
                [[ -z "$requested_file" ]] || die 'Only one filename may be supplied'
                requested_file=$1
            fi
            break
            ;;
        -*) die "Unknown option: $1 (use --help for usage)" ;;
        *)
            [[ -z "$requested_file" ]] || die 'Only one filename may be supplied'
            requested_file=$1
            ;;
    esac
    shift
done

# A filename and a bulk selector are different inputs. Rejecting both avoids
# accidentally sweeping a library when a caller intended one file.
if [[ "$selection_mode" != single && -n "$requested_file" ]]; then
    die 'A filename cannot be combined with --dir or --all'
fi
if [[ "$increment" == true && "$selection_mode" != single ]]; then
    die '--increment is only valid for one song'
fi
if [[ "$skip_mpd" == true ]]; then
    [[ "$selection_mode" != all ]] || die '--all requires MPD and cannot be combined with --skip-mpd'
    [[ "$selection_mode" != single || -n "$requested_file" ]] ||
        die '--skip-mpd requires an explicit MP3 file or --dir'
fi
if [[ "$auto_sync" == true && "$report_only" == true ]]; then
    die '--auto and --report-only cannot be combined'
fi
if [[ -n "$jobs_override" && ! "$jobs_override" =~ ^[1-9][0-9]*$ ]]; then
    die '--jobs requires a positive integer'
fi
if [[ -n "$jobs_override" && ${#jobs_override} -gt 3 ]]; then
    die '--jobs must be 999 or less'
fi
if [[ -n "$jobs_override" && "$selection_mode" == single ]]; then
    die '--jobs is only valid with --dir or --all'
fi

# Resolve the env file relative to this script, not the caller's current
# directory. This is what allows the script and env file to move together.
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
config_file="$script_dir/sync_one_playcount.env"
[[ -f "$config_file" ]] || die "Missing $config_file (copy sync_one_playcount.env.example and configure it)"
# shellcheck source=sync_one_playcount.env.example
source "$config_file"

: "${MPD_HOST:=localhost}"
: "${LASTFM_API_KEY:=}"
: "${LASTFMUSERNAME:=}"
: "${NOINCREMENT:=}"

for command_name in mid3v2 realpath; do
    command -v "$command_name" >/dev/null 2>&1 || die "Required command missing: $command_name"
done
if [[ "$increment" == true ]]; then
    command -v cut >/dev/null 2>&1 || die 'Required command missing: cut'
fi
if [[ "$skip_mpd" == false ]]; then
    command -v mpc >/dev/null 2>&1 || die 'Required command missing: mpc'
fi
if [[ "$selection_mode" == directory ]]; then
    command -v find >/dev/null 2>&1 || die 'Required command missing: find'
fi
if [[ "$skip_lastfm" == false && -n "$LASTFM_API_KEY" && -n "$LASTFMUSERNAME" ]]; then
    for command_name in exiftool jq curl; do
        command -v "$command_name" >/dev/null 2>&1 || die "Required command missing: $command_name"
    done
fi
[[ -n "${MUSIC_DIR:-}" ]] || die "MUSIC_DIR is not set in $config_file"
music_dir=$(realpath -e -- "$MUSIC_DIR") || die "Music directory does not exist: $MUSIC_DIR"

# Bulk work is a pool of independent single-song runs. Reusing this script
# keeps the comparison and write rules identical in all three modes. Workers
# write to temporary logs; the parent prints each completed log as one block
# so parallel output cannot mix different songs together.
run_bulk() {
    local directory candidate listing answer cores jobs total launched completed failed find_list
    local track output_file child_pid finished_pid result
    local -a tracks=() worker_options=()
    local -A outputs=() paths=()

    if [[ "$selection_mode" == directory ]]; then
        # Relative directories are MPD-style paths under MUSIC_DIR. An absolute
        # directory is also accepted, but must resolve inside that same root.
        if [[ "$requested_dir" == /* ]]; then
            candidate=$requested_dir
        elif [[ -d "$music_dir/$requested_dir" ]]; then
            candidate="$music_dir/$requested_dir"
        else
            candidate=$requested_dir
        fi
        directory=$(realpath -e -- "$candidate") || die "Directory not found: $requested_dir"
        [[ -d "$directory" ]] || die "Not a directory: $requested_dir"
        [[ "$directory" == "$music_dir" || "$directory" == "$music_dir/"* ]] ||
            die "Directory must be inside MUSIC_DIR: $requested_dir"
        # NUL separators preserve spaces and shell punctuation in filenames.
        # Capture find's exit status before starting workers: process
        # substitution would silently turn an incomplete scan into success.
        find_list=$(mktemp "${TMPDIR:-/tmp}/sync-one-find.XXXXXX") ||
            die 'Could not create a temporary file for the directory scan'
        if ! find "$directory" -type f -iname '*.mp3' -print0 > "$find_list"; then
            rm -f -- "$find_list"
            die 'Could not scan the selected directory completely'
        fi
        while IFS= read -r -d '' track; do
            tracks+=("$track")
        done < "$find_list"
        rm -f -- "$find_list"
    else
        # --all means MPD's own catalog, not merely the files currently on disk.
        # MPD returns one URI per line. Missing local files are reported by the
        # single-song worker without aborting the rest of the library.
        listing=$(mpc --host "$MPD_HOST" listall) || die 'Could not list the MPD library'
        while IFS= read -r track; do
            [[ "${track,,}" == *.mp3 ]] && tracks+=("$track")
        done <<< "$listing"
    fi

    total=${#tracks[@]}
    (( total > 0 )) || die 'No MP3 files found for this selection'

    if [[ "$auto_sync" == true ]]; then
        worker_options+=(--auto)
    elif [[ "$report_only" == true ]]; then
        worker_options+=(--report-only)
    else
        # One explicit decision covers the whole bulk run. The default No is
        # read-only, so a user can inspect counts without writing thousands of
        # tags or stickers or answering one prompt per file.
        answer=''
        read -r -p "Write the highest count for all $total songs? [y/N] " answer || true
        case "$answer" in
            y|Y|yes|YES|Yes) worker_options+=(--auto) ;;
            *) worker_options+=(--report-only); printf 'Reporting only; no changes will be made.\n' ;;
        esac
    fi
    [[ "$skip_lastfm" == false ]] || worker_options+=(--skip-lastfm)
    [[ "$skip_mpd" == false ]] || worker_options+=(--skip-mpd)

    # A bulk write should not alter thousands of MP3s when MPD is already
    # unreachable. Check connectivity before launching workers; a connection
    # lost later is still reported per song as a partial failure.
    if [[ "$skip_mpd" == false && " ${worker_options[*]} " == *' --auto '* ]]; then
        mpc --host "$MPD_HOST" version >/dev/null 2>&1 ||
            die 'MPD is unavailable; no bulk writes were started'
    fi

    # More CPU cores permit more concurrent songs, but the default cap avoids
    # overwhelming MPD, the Last.fm API, and storage with 100+ workers.
    cores=$(getconf _NPROCESSORS_ONLN 2>/dev/null) || cores=1
    [[ "$cores" =~ ^[1-9][0-9]*$ ]] || cores=1
    jobs=$cores
    (( jobs <= 8 )) || jobs=8
    [[ -z "$jobs_override" ]] || jobs=$jobs_override
    (( jobs <= total )) || jobs=$total

    printf 'Selected %s MP3 files; using %s background workers.\n' "$total" "$jobs"
    if [[ "$skip_lastfm" == false && -n "$LASTFM_API_KEY" ]]; then
        printf 'Last.fm lookup is enabled for each song; --skip-lastfm avoids those requests.\n'
    fi

    bulk_tmpdir=$(mktemp -d "${TMPDIR:-/tmp}/sync-one-playcount.XXXXXX") ||
        die 'Could not create a temporary directory for worker output'
    trap 'rm -rf -- "$bulk_tmpdir"' EXIT
    trap 'for child_pid in "${!outputs[@]}"; do kill "$child_pid" 2>/dev/null || true; done; exit 130' INT TERM
    launched=0 completed=0 failed=0
    while (( completed < total )); do
        while (( launched < total && ${#outputs[@]} < jobs )); do
            output_file="$bulk_tmpdir/$launched.log"
            bash "$script_path" "${worker_options[@]}" -- "${tracks[$launched]}" >"$output_file" 2>&1 &
            child_pid=$!
            outputs[$child_pid]=$output_file
            paths[$child_pid]=${tracks[$launched]}
            ((launched+=1))
        done
        finished_pid=''
        if wait -n -p finished_pid "${!outputs[@]}"; then
            result=0
        else
            result=$?
        fi
        [[ -n "$finished_pid" ]] || die 'Worker wait was interrupted'
        printf '\n[%s/%s] %s\n' "$((completed+1))" "$total" "${paths[$finished_pid]}"
        cat -- "${outputs[$finished_pid]}"
        rm -- "${outputs[$finished_pid]}"
        unset "outputs[$finished_pid]"
        unset "paths[$finished_pid]"
        ((completed+=1))
        (( result == 0 )) || ((failed+=1))
    done
    printf '\nFinished: %s songs, %s failures.\n' "$completed" "$failed"
    (( failed == 0 ))
}

script_path=$(realpath -e -- "${BASH_SOURCE[0]}") || die 'Cannot resolve script path'
if [[ "$selection_mode" != single ]]; then
    run_bulk
    exit $?
fi

# The original single-song path still handles an explicit MP3 or the currently
# playing MPD URI. Bulk workers reach this same path with one selected file.
if [[ -z "$requested_file" ]]; then
    requested_file=$(mpc --host "$MPD_HOST" --format '%file%' current 2>/dev/null) ||
        die "Could not get the currently playing song from MPD"
    [[ -n "$requested_file" ]] || die "MPD is not currently playing a song"
fi

# MPD sticker commands require a URI relative to MUSIC_DIR. Canonicalizing
# paths first prevents paths outside the music root from being passed to MPD.
if [[ "$requested_file" = /* ]]; then
    full_file=$(realpath -e -- "$requested_file") || die "File not found: $requested_file"
elif [[ -f "$music_dir/$requested_file" ]]; then
    full_file=$(realpath -e -- "$music_dir/$requested_file") || die "File not found: $requested_file"
else
    full_file=$(realpath -e -- "$requested_file") || die "File not found: $requested_file"
fi
[[ -f "$full_file" ]] || die "Not a file: $full_file"
[[ "${full_file,,}" == *.mp3 ]] || die "This script supports MP3 files only: $full_file"
[[ "$full_file" == "$music_dir/"* ]] ||
    die "File must be inside MUSIC_DIR: $full_file"
mpd_file=${full_file#"$music_dir/"}

valid_count() {
    # Bash arithmetic is signed; a small bound also excludes corrupt metadata.
    [[ "$1" =~ ^[0-9]+$ && ${#1} -le 18 ]]
}
encode_log_path() {
    # Keep TSV rows intact while retaining a reversible path for unusual names.
    local value=$1
    value=${value//%/%25}
    value=${value//$'\t'/%09}
    value=${value//$'\n'/%0A}
    value=${value//$'\r'/%0D}
    value=${value//$'\x1f'/%1F}
    printf '%s' "$value"
}
show_count() {
    # Missing and zero are distinct: an explicit zero is a known count.
    local label=$1 value=$2
    if [[ -n "$value" ]]; then
        printf '%-22s %s\n' "$label:" "$value"
    else
        printf '%-22s %s\n' "$label:" '(not found)'
    fi
}

# MPD owns its sticker database; ask MPD rather than reading its on-disk file.
# A missing sticker is an empty source, not zero: another source may still win.
sticker_playcount=''
if [[ "$skip_mpd" == false ]]; then
    sticker_reply=$(mpc --host "$MPD_HOST" sticker "$mpd_file" get playCount 2>/dev/null) || sticker_reply=''
    if [[ "$sticker_reply" == *=* ]]; then
        sticker_playcount=${sticker_reply##*=}
    fi
fi

# mid3v2 displays user-defined ID3 text frames as TXXX=NAME=VALUE. Read the
# exact two frame names so an unrelated play counter cannot enter the maximum.
mp3_FMPS_playcount=''
mp3_playcount=''
tag_listing=$(mid3v2 -l "$full_file" 2>/dev/null) || die "Could not read MP3 ID3 tags: $full_file"
spacing_only() {
    local remaining=$1 spacing
    remaining=${remaining//[[:space:]]/}
    # UTF-8 byte sequences work even under LC_ALL=C, where Bash does not
    # expand \u escapes and its [[:space:]] class is ASCII-only. Include
    # Unicode whitespace and common zero-width spacing characters.
    for spacing in $'\xc2\x85' $'\xc2\xa0' $'\xe1\x9a\x80' \
        $'\xe2\x80\x80' $'\xe2\x80\x81' $'\xe2\x80\x82' $'\xe2\x80\x83' \
        $'\xe2\x80\x84' $'\xe2\x80\x85' $'\xe2\x80\x86' $'\xe2\x80\x87' \
        $'\xe2\x80\x88' $'\xe2\x80\x89' $'\xe2\x80\x8a' $'\xe2\x80\x8b' \
        $'\xe2\x80\xa8' $'\xe2\x80\xa9' $'\xe2\x80\xaf' \
        $'\xe2\x81\x9f' $'\xe2\x81\xa0' $'\xe3\x80\x80' $'\xef\xbb\xbf'; do
        remaining=${remaining//"$spacing"/}
    done
    [[ -z "$remaining" ]]
}
last_count_frame=''
while IFS= read -r tag_line; do
    if [[ "$tag_line" != [A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9]=* ]]; then
        # mid3v2 prints an embedded newline as a continuation line. A count
        # like "4<newline>bad" is invalid, even though its first line is 4.
        # Blank separator lines do not change the numeric value.
        if [[ -n "$last_count_frame" ]]; then
            if ! spacing_only "$tag_line"; then
                printf -v "$last_count_frame" '%s' ''
                last_count_frame=''
            fi
        fi
        continue
    fi
    last_count_frame=''
    [[ "$tag_line" == TXXX=*=* ]] || continue
    tag_name=${tag_line#TXXX=}
    tag_value=${tag_name#*=}
    tag_name=${tag_name%%=*}
    case "${tag_name^^}" in
        FMPS_PLAYCOUNT) mp3_FMPS_playcount=$tag_value; last_count_frame=mp3_FMPS_playcount ;;
        PLAYCOUNT)      mp3_playcount=$tag_value; last_count_frame=mp3_playcount ;;
    esac
done <<< "$tag_listing"

# The lookup order follows fetch_lastfm.sh, but calls only track.getInfo.
# No similar-track, tag, or artist requests are made. The service is read-only
# here: arbitrary remote playcounts cannot be set by this script.
lastfm_playcount=''
lastfm_lookup() {
    local key=$1 value=$2 response candidate
    [[ -n "$value" ]] || return 1
    # curl encodes artist/title/MBID values, including spaces and punctuation.
    # A failed request leaves this source empty so local counts still work.
    local request=(
        --fail --silent --max-time 15 --get
        --data-urlencode 'method=track.getInfo'
        --data-urlencode "api_key=$LASTFM_API_KEY"
        --data-urlencode "username=$LASTFMUSERNAME"
        --data-urlencode 'format=json'
    )
    if [[ "$key" == mbid ]]; then
        request+=(--data-urlencode "mbid=$value")
    else
        request+=(--data-urlencode 'autocorrect=1'
                  --data-urlencode "artist=$value"
                  --data-urlencode "track=$title")
    fi
    response=$(curl "${request[@]}" 'https://ws.audioscrobbler.com/2.0/' 2>/dev/null) || return 1
    candidate=$(jq -r '.track.userplaycount // empty' <<< "$response" 2>/dev/null) || return 1
    if valid_count "$candidate"; then
        lastfm_playcount=$candidate
        return 0
    fi
    return 1
}

if [[ "$skip_lastfm" == true ]]; then
    : # An explicit offline mode avoids API calls during large library runs.
elif [[ -n "$LASTFM_API_KEY" && -n "$LASTFMUSERNAME" ]]; then
    artist=''
    albumartist=''
    title=''
    mbid_track=''
    mbid_release_track=''
    # MusicBrainz IDs are tried first, matching the older fetch_lastfm.sh
    # lookup order. Artist/title comes from file tags, with MPD as fallback.
    file_json=$(exiftool -json -s -- "$full_file" 2>/dev/null) || file_json=''
    if [[ -n "$file_json" ]]; then
        # NUL separators keep embedded line breaks in tag values from shifting
        # the artist, title, and MBID fields.
        mapfile -d '' -t fields < <(jq -j '.[0] | to_entries | map({key:(.key | ascii_downcase | gsub("[^a-z0-9]"; "")), value:.value}) | from_entries | [.artist // "", .band // .albumartist // "", .title // "", .musicbrainzworkid // .musicbrainztrackid // "", .musicbrainzreleasetrackid // ""] | .[] | tostring + "\u0000"' <<< "$file_json" 2>/dev/null)
        artist=${fields[0]:-}
        albumartist=${fields[1]:-}
        title=${fields[2]:-}
        mbid_track=${fields[3]:-}
        mbid_release_track=${fields[4]:-}
    fi
    if [[ "$skip_mpd" == false && ( -z "$artist" || -z "$title" ) ]]; then
        mpd_artist=$(mpc --host "$MPD_HOST" --format '%artist%' \
            find filename "$mpd_file" 2>/dev/null) || mpd_artist=''
        mpd_albumartist=$(mpc --host "$MPD_HOST" --format '%albumartist%' \
            find filename "$mpd_file" 2>/dev/null) || mpd_albumartist=''
        mpd_title=$(mpc --host "$MPD_HOST" --format '%title%' \
            find filename "$mpd_file" 2>/dev/null) || mpd_title=''
        artist=${artist:-$mpd_artist}
        albumartist=${albumartist:-$mpd_albumartist}
        title=${title:-$mpd_title}
    fi
    lastfm_lookup mbid "$mbid_track" ||
    lastfm_lookup mbid "$mbid_release_track" ||
    { [[ -n "$title" ]] && lastfm_lookup artist "$artist"; } ||
    { [[ -n "$title" && "$albumartist" != "$artist" ]] &&
      lastfm_lookup artist "$albumartist"; } || true
else
    warn "Last.fm API key or username is missing; Last.fm count unavailable"
fi

# Reject malformed values before arithmetic. Count strings are limited to 18
# digits so Bash's signed integer comparison cannot overflow on bad metadata.
for count_name in sticker_playcount mp3_FMPS_playcount mp3_playcount lastfm_playcount; do
    count_value=${!count_name}
    if [[ -n "$count_value" ]] && ! valid_count "$count_value"; then
        warn "Ignoring invalid $count_name value: $count_value"
        printf -v "$count_name" '%s' ''
    fi
done

printf 'File: %s\n' "$full_file"
if [[ "$skip_mpd" == false ]]; then
    printf 'MPD path: %s\n' "$mpd_file"
fi
printf '\n'
if [[ "$skip_mpd" == true ]]; then
    printf '%-22s %s\n' 'MPD sticker playCount:' '(skipped)'
else
    show_count 'MPD sticker playCount' "$sticker_playcount"
fi
show_count 'MP3 FMPS_PLAYCOUNT' "$mp3_FMPS_playcount"
show_count 'MP3 PLAYCOUNT' "$mp3_playcount"
show_count 'Last.fm user playcount' "$lastfm_playcount"

highest=''
highest_sources=()
# Numeric comparison matters: lexical comparison would rank "9" above "10".
for source in sticker_playcount mp3_FMPS_playcount mp3_playcount lastfm_playcount; do
    value=${!source}
    [[ -n "$value" ]] || continue
    if [[ -z "$highest" ]] || (( 10#$value > 10#$highest )); then
        highest=$value
        highest_sources=("$source")
    elif (( 10#$value == 10#$highest )); then
        highest_sources+=("$source")
    fi
done

if [[ -z "$highest" ]]; then
    printf '\nHighest: none found.\n'
    [[ "$increment" == true ]] || { printf 'Nothing to synchronize.\n'; exit 0; }
else
    highest=$((10#$highest))
    printf '\nHighest: %s (from %s)\n' "$highest" "${highest_sources[*]}"
fi

sync_count=$highest
if [[ "$increment" == true ]]; then
    nowplaying_file="$script_dir/logs/nowplaying"
    [[ -r "$nowplaying_file" ]] || die '--increment requires a readable logs/nowplaying record'
    IFS= read -r nowplaying_row < "$nowplaying_file" ||
        die 'Could not read logs/nowplaying'
    # The watcher writes the original six TSV fields followed by player name.
    # Read from one snapshot so concurrent atomic replacements cannot mix rows.
    logged_file=$(cut -f6 <<< "$nowplaying_row")
    logged_player=$(cut -f7 <<< "$nowplaying_row")
    [[ -n "$logged_player" && "$logged_player" =~ ^[A-Za-z0-9_.-]+$ ]] ||
        die 'logs/nowplaying has no valid player name; run watch_mpris.sh first'
    [[ "$logged_file" == "$(encode_log_path "$full_file")" ]] ||
        die 'logs/nowplaying is for a different file; no changes made'

    excluded=false
    IFS=, read -r -a noincrement_patterns <<< "$NOINCREMENT"
    for pattern in "${noincrement_patterns[@]}"; do
        pattern=${pattern//[[:space:]]/}
        [[ -n "$pattern" ]] || continue
        pattern=${pattern,,}
        if [[ "${logged_player,,}" == *${pattern}* ]]; then
            excluded=true
            break
        fi
    done
    if [[ "$excluded" == true ]]; then
        [[ -n "$highest" ]] || { printf 'NOINCREMENT matches %s; nothing to synchronize.\n' "$logged_player"; exit 0; }
        printf 'NOINCREMENT matches %s; target remains %s.\n' "$logged_player" "$sync_count"
    else
        sync_count=$(( ${highest:-0} + 1 ))
        printf 'Incrementing for %s; target: %s.\n' "$logged_player" "$sync_count"
    fi
fi

if [[ "$report_only" == true ]]; then
    printf 'Read-only report; no changes made.\n'
    exit 0
elif [[ "$auto_sync" == true ]]; then
    printf 'Auto mode: synchronizing to %s.\n' "$sync_count"
else
    answer=''
    if [[ "$skip_mpd" == true ]]; then
        read -r -p "Write $sync_count to both MP3 tags? [y/N] " answer || true
    else
        read -r -p "Write $sync_count to MPD playCount and both MP3 tags? [y/N] " answer || true
    fi
    case "$answer" in
        y|Y|yes|YES|Yes) ;;
        *) printf 'No changes made.\n'; exit 0 ;;
    esac
fi

failed=0
# Write both destinations independently. If one write fails, continue with
# the other, report the partial failure, and return a nonzero exit status.
# mid3v2 replaces both TXXX frames in one call, avoiding a half-updated file.
if [[ "$skip_mpd" == false ]]; then
    if ! mpc --host "$MPD_HOST" sticker "$mpd_file" set playCount "$sync_count" >/dev/null; then
        warn "Could not update MPD playCount sticker"
        failed=1
    else
        sticker_playcount=$sync_count
        printf 'Updated MPD sticker playCount: %s\n' "$sticker_playcount"
    fi
fi
if ! mid3v2 --TXXX "FMPS_PLAYCOUNT:$sync_count" --TXXX "PLAYCOUNT:$sync_count" "$full_file"; then
    warn "Could not update MP3 playcount tags"
    failed=1
else
    mp3_FMPS_playcount=$sync_count
    mp3_playcount=$sync_count
    printf 'Updated MP3 FMPS_PLAYCOUNT: %s\nUpdated MP3 PLAYCOUNT: %s\n' \
        "$mp3_FMPS_playcount" "$mp3_playcount"
fi
printf 'Last.fm user playcount remains %s (read only).\n' "${lastfm_playcount:-unavailable}"
exit "$failed"
