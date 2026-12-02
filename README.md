# Sync MP3 playcounts

`sync_one_playcount.sh` compares the MPD `playCount` sticker, the MP3's
`FMPS_PLAYCOUNT` and `PLAYCOUNT` tags, and the Last.fm user's playcount. When
you confirm a write (or pass `--auto`), it copies the highest valid count to
both MP3 tags and, when enabled, the MPD sticker. Last.fm is read only.

Copy `sync_one_playcount.env.example` to `sync_one_playcount.env` beside the
script and set `MUSIC_DIR`. Set `MPD_HOST` if you use MPD. Set the Last.fm API
key and username if you want Last.fm lookups; otherwise use `--skip-lastfm`.
Run `./sync_one_playcount.sh --help` for all options.

If you do not use MPD, pass `--skip-mpd` with an MP3 path or `--dir DIR`. This
skips all MPD reads and writes. Your music player must pick up the updated MP3
tags on its own; this script does not update that player's library or playcount
database.
