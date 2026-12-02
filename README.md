# Sync MP3 playcounts

# Why This Exists

When last.fm suddenly decided to charge for hobbyist API access, requiring either users to get Pro or *force the developers to go pro and share their API key* (which I'm betting will quickly hit rate limits and force users to pay).

On one hand, I understand that last.fm has to make money to pay for itself. On the other hand, that service is *absolutely worthless* without the data we have given it.

Hence, these repository.

I was already working on several scripts to gather data locally; I have here pulled out the thing I (and most people, in my experience) are interested in:  tracking and synchronizing playcounts.

`Fooyin` -- among other local music players -- can write playcounts to MP3 tags, and `MPD` (my main player) has the stickerfile that `myMPD` and other clients can read and write to.

The first script, `sync_one_playcount.sh`, synchronizes the playcount metadata (in two fields for compatibility) in the MP3 itself with MPD's stickerfile and -- if you pay for it -- last.fm's recorded playcount.  If MPD isn't present or accessible, it still records it in the MP3 metadata, which most other media players will pick up.  Because it's BASH, it should be easily adaptable if your music player of choice reads a different tag. It can also update and synchronize playcounts for the currently playing (using MPD) track or an arbitrary directory (including, say, `~/Music`.)

The second script, `watch_mpris.sh`, uses [`playerctl`](https://github.com/altdesktop/playerctl), available in many repositories, so that your playcounts *stay* updated, regardless of player.  The script uses `playerctl` to  monitor *any* MPRIS-aware player it can find (you can tell it to ignore some if you like) for track changes, then calls the update script.  It can either increment the playcount by one for players that do not write that tag to the file, or *not* increment it if you're using a player like `fooyin` that writes to the tags on its own. It not only keeps track of the "last seen" track for players individually, but also writes out the basic metadata of the most recently seen track change if you have conky or other scripts that pick up and use such data.

Me? I'm giving `last.fm` the US$5 for one month and synchronizing playcounts with my whole library.  And then because I'll have that data *here*, in ways *I* control, they won't get a single byte or nickel more from me.

A last note: I'd been working on something *far* more extensive that is now completely dead in the water. I saw the notice from last.fm the day after it was put in place.  While this is built upon and adapted from code I originally hand-wrote, it's been extensively modified by an AI tool to be these standalone scripts (and back into BASH from where I'd been using Python). **That said**, the use of this tool in no way, shape, or form requires the further use of AI/ML tools, and that's on purpose. 

- Steven

# Synchronize Playcounts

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

# Watch MPRIS players

Run `./watch_mpris.sh` to follow all MPRIS players through `playerctl`. It
records each new playing track in `logs/PLAYERNAME` and updates
`logs/nowplaying` with the latest qualifying track from any player. The watcher
only reads playcounts; it does not increment them or change MP3 tags.

Set `NOTRACK` in `sync_one_playcount.env` to a comma-separated list of
case-insensitive wildcard fragments. Any matching player is ignored, including
players that appear after the watcher starts. Empty entries are ignored. The
watcher applies these patterns to the player names in playerctl's output.

The log files contain one tab-separated line. The first six columns are
artist, album artist, title, album, highest valid playcount, and absolute file
path, in that order. Per-player files append the MPRIS track ID and source URL
as columns seven and eight so the watcher can recognize the same track after
a restart. Tabs and line breaks in metadata are replaced with spaces. The
playcount and file path are empty when the track is not a local MP3 in
`MUSIC_DIR` or no valid count was found. Only local `file://` URLs yield a file
path; streams can still update the title and artist fields.

`playerctl`, Python 3, and the dependencies used by `sync_one_playcount.sh`
must be installed. The watcher reads MPD stickers when MPD is reachable and
otherwise skips MPD. It reads Last.fm if configured. Since MPRIS does not
provide a completed-play event, a track change here does not prove that a song
was played through.

## Extensive AI/LLM Use

![button_extensive-ai-use](https://i.imgur.com/aYq2HvX.png)

The code in this repository has been significantly written or altered by an AI tool with human supervision.  The instructions to the AI agents were detailed, step-by-step pseudocode with very specific limitations.  Whenever possible, the code is also explicitly and extensively commented so that it may be audited to determine that it does what it says it does.  Again, while the code in this repository works for me and I am using it, it should be considered a proof-of-concept for others to refine, fix, and build upon.  

You are encouraged to fork and refine or rebuild this program or create something better that has the same functionality.

This is closer to what most people would call "vibe coded". 

## Using This Code Does Not Use AI Further

![button_not_needed_for_use](https://i.imgur.com/Gpx6whn.png)

While the code or portions of this repository may (or may not) have used AI/LLMs in its creation as detailed elsewhere, it is designed explicitly to NOT require or use AI/LLMs in order to use it. The whole point is to create a tool so that it makes the further usage of AI/LLM *unneeded*, *inefficient*, and *pointless*. Additionally, it should be largely commented in a way that it clearly explains not only *what* is being done, but *how*. 
