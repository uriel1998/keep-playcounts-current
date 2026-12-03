# Changelog

## Unreleased

### Added

- `watch_mpris.sh --loud` prints tracked changes and synchronizer output to
  stdout.

### Fixed

- In progress: make Ctrl-C stop the watcher and its `playerctl` process tree.

## 0.1.0 - 2026-12-02

### Added

- Example systemd user service and README installation instructions for the
  MPRIS watcher.
- 0BSD license for the source code and example service unit.
- README header artwork and updated project introduction.
- Optional `--increment` for single-song synchronization, with `NOINCREMENT`
  wildcard exclusions based on the last player recorded by the MPRIS watcher.
- MPRIS watcher that records each player's latest track and a shared
  `logs/nowplaying` snapshot, with wildcard exclusions from `NOTRACK`.
- Standalone Bash script to compare MPD `playCount` stickers, MP3
  `FMPS_PLAYCOUNT` and `PLAYCOUNT` tags, and Last.fm user playcounts. It writes
  the highest valid count to local destinations after confirmation or with
  `--auto`; Last.fm remains read only.
- Single file, recursive `--dir`, and MPD library `--all` selection. Bulk runs
  support parallel workers with `--jobs` and one confirmation for the run.
- `--skip-lastfm` for local only operation and `--skip-mpd` for explicit files
  or directory scans without MPD.
- An example configuration file and a README covering setup and MPD-free use.

### Changed

- `--increment` starts a track at 1 when no source has a count, unless its
  player matches `NOINCREMENT`.
- Preserve unusual file paths in watcher logs with reversible percent escapes,
  and retry a track change when a log write fails.
- Accept count tags with whitespace-only continuation lines while rejecting
  non-spacing continuation text.
- Preserve line breaks in metadata used for Last.fm lookups, and stop bulk
  directory scans when `find` fails.
- The watcher now calls the synchronizer for local MP3 track changes and logs
  the resulting count. `logs/nowplaying` includes the player name for
  `NOINCREMENT` matching; the first six columns remain the same.
- The README now has concise setup, dependency, and usage instructions for
  both scripts.
- Bulk writes check MPD connectivity before changing files when MPD is in use.
  Worker failures are reported while the remaining songs continue.
- Command requirements depend on the selected modes, so MPD and Last.fm tools
  are only required when those sources are enabled.
