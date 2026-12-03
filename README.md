# Sync MP3 playcounts

# Why This Exists

In a nice holiday present of enshittification, last.fm suddenly decided to charge for API access for ANY project, no matter if it was hobbyist, FOSS, commercial, or otherwise.  Their policy now requires users to get Pro or *forces the developers to go pro and share their API key* (which I'm betting will quickly hit rate limits and force users to pay).

![header](https://i.imgur.com/1dmL2Yv.jpeg)

(Image adapted from [Novaskin](https://minecraft.novaskin.me/wallpapers/run2) and my personal Minecraft skin)

On one hand, I understand that last.fm has to make money to pay for itself. On the other hand, that service is *absolutely worthless* without the data we have given it.

Hence, these repository.

I was already working on several scripts to gather data locally; I have here pulled out the thing I (and most people, in my experience) are interested in:  tracking and synchronizing playcounts.

`Fooyin` -- among other local music players -- can write playcounts to MP3 tags, and `MPD` (my main player) has the stickerfile that `myMPD` and other clients can read and write to.

The first script, `sync_one_playcount.sh`, synchronizes the playcount metadata (in two fields for compatibility) in the MP3 itself with MPD's stickerfile and -- if you pay for it -- last.fm's recorded playcount.  If MPD isn't present or accessible, it still records it in the MP3 metadata, which most other media players will pick up.  Because it's BASH, it should be easily adaptable if your music player of choice reads a different tag. It can also update and synchronize playcounts for the currently playing (using MPD) track or an arbitrary directory (including, say, `~/Music`.)

The second script, `watch_mpris.sh`, uses [`playerctl`](https://github.com/altdesktop/playerctl), available in many repositories, so that your playcounts *stay* updated, regardless of player.  The script uses `playerctl` to  monitor *any* MPRIS-aware player it can find (you can tell it to ignore some if you like) for track changes, then calls the update script.  It can either increment the playcount by one for players that do not write that tag to the file, or *not* increment it if you're using a player like `fooyin` that writes to the tags on its own. It not only keeps track of the "last seen" track for players individually, but also writes out the basic metadata of the most recently seen track change if you have conky or other scripts that pick up and use such data.

Me? I'm giving `last.fm` the US$5 for one month and synchronizing playcounts with my whole library.  And then because I'll have that data *here*, in ways *I* control, they won't get a single byte or nickel more from me.

I encourage you to use this repository to do the same.

A last note: I'd been working on something *far* more extensive that is now completely dead in the water. I saw the notice from last.fm the day after it was put in place.  While this is built upon and adapted from code I originally hand-wrote, it's been extensively modified by an AI tool to be these standalone scripts (and back into BASH from where I'd been using Python). **That said**, the use of this tool in no way, shape, or form requires the further use of AI/ML tools, and that's on purpose. 

- Steven

# Usage

Copy `sync_one_playcount.env.example` to `sync_one_playcount.env` and set
`MUSIC_DIR`. Set `MPD_HOST` and Last.fm credentials if used. The real env file
is ignored by Git.

Dependencies: Bash, `mid3v2`, `realpath`; `mpc` for MPD; `exiftool`, `jq`, and
`curl` for Last.fm; `find` for directory scans; `playerctl`, Python 3, `cut`,
`mktemp`, and `setsid` for the watcher.

## sync_one_playcount.sh

Compares MPD stickers, two MP3 playcount tags, and Last.fm, then writes the
highest valid count to local destinations after confirmation. `--auto` skips
confirmation; `--dir` scans recursively and `--all` scans MPD's library.

```bash
./sync_one_playcount.sh 'Artist/Album/song.mp3'
./sync_one_playcount.sh --dir 'Artist/Album' --auto
./sync_one_playcount.sh --skip-mpd --skip-lastfm --auto 'Artist/Album/song.mp3'
```

For a single song, `--increment` adds one unless the matching player in
`logs/nowplaying` matches `NOINCREMENT`; it requires the same filepath in that
record. If no count exists, it starts at 1 for players that increment. With
`--skip-mpd`, your player must pick up updated MP3 tags itself.
Run `./sync_one_playcount.sh --help` for all options.

## watch_mpris.sh

```bash
./watch_mpris.sh
./watch_mpris.sh --loud
```

Follows all MPRIS players and calls the synchronizer with `--increment --auto`
for local MP3s. `NOTRACK` ignores matching players; players matching
`NOINCREMENT` sync without adding one. Both accept comma-separated,
case-insensitive wildcard fragments. `--loud` prints each recorded track
change and the synchronizer's output to stdout. Press Ctrl-C to stop a
foreground watcher.

Tab-separated `logs/PLAYERNAME` and `logs/nowplaying` record artist, album
artist, title, album, highest playcount, and filepath. `nowplaying` adds the
player name; per-player files add the MPRIS track ID and URL. Streams have no
local count. Percent signs and control characters in logged filepaths use
percent escapes so tab-separated rows stay intact. A track change does not
prove a complete play.

### Run as a systemd user service

The example unit starts the watcher when your user service manager starts and
restarts it if it exits. Install it under your user account, without `sudo`:

```bash
mkdir -p ~/.config/systemd/user
cp watch_mpris.service.example ~/.config/systemd/user/watch_mpris.service
${EDITOR:-nano} ~/.config/systemd/user/watch_mpris.service
systemctl --user daemon-reload
systemctl --user enable --now watch_mpris.service
```

In the editor, replace `/absolute/path/to/watch_mpris.sh` in `ExecStart` with
the script's actual absolute path. Keep `watch_mpris.sh`,
`sync_one_playcount.sh`, and `sync_one_playcount.env` together; the service
creates `logs/` beside them when it receives track changes. Run the service
from a login session whose user D-Bus can see your MPRIS players. To check its
status and output (add `--loud` to `ExecStart` to include track updates in the
journal):

```bash
systemctl --user status watch_mpris.service
journalctl --user -u watch_mpris.service -f
```

## Known Bugs

You may have to kill the watcher process manually using `kill` or `pkill`. Still working on this.

## License

The source code and example service unit are available under the [0BSD
license](LICENSE). Images and linked artwork are not covered by this license.

## Extensive AI/LLM Use

![button_extensive-ai-use](https://i.imgur.com/aYq2HvX.png)

The code in this repository has been significantly written or altered by an AI tool with human supervision.  The instructions to the AI agents were detailed, step-by-step pseudocode with very specific limitations.  Whenever possible, the code is also explicitly and extensively commented so that it may be audited to determine that it does what it says it does.  Again, while the code in this repository works for me and I am using it, it should be considered a proof-of-concept for others to refine, fix, and build upon.  

You are encouraged to fork and refine or rebuild this program or create something better that has the same functionality.

This is closer to what most people would call "vibe coded". 

## Using This Code Does Not Use AI Further

![button_not_needed_for_use](https://i.imgur.com/Gpx6whn.png)

While the code or portions of this repository may (or may not) have used AI/LLMs in its creation as detailed elsewhere, it is designed explicitly to NOT require or use AI/LLMs in order to use it. The whole point is to create a tool so that it makes the further usage of AI/LLM *unneeded*, *inefficient*, and *pointless*. Additionally, it should be largely commented in a way that it clearly explains not only *what* is being done, but *how*. 
