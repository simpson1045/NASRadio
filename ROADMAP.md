# Roadmap

What is planned or wanted. Not a promise, and not in order. Open an issue if you
want to pick one up.

## Making it easy to run
- Done: generic Docker deployment, native install docs, prebuilt downloads for
  Android, Windows, macOS and Linux on every GitHub release, in-app updates,
  CI (`flutter analyze`, the tests and a backend compile check on every pull
  request), Android release builds signed with a project key.
- A one-command install script, and a first-run installer that sets up the
  server and the app together.
- ARM images (the Essentia sidecar is x86-64 only).
- A web app: play from any browser without installing anything.
- An iPhone and iPad app.

## Smart playlists and discovery
- Smart playlists: Never Played, On Repeat, Rediscover, by mood, by BPM, and a
  rules builder (the mood and BPM data already exists from the Essentia
  sidecar).
- Home screen shelves: On Repeat, Rediscover, This Day in History, Trending.
- Music recommendations from your own listening (today the recommender only
  covers podcasts).
- Similar artists on the artist page (the backend already fetches them).
- Listening stats any time of year, not just in Wrapped.

## AI DJ
- Spoken intros and short commentary between songs, read by a local
  text-to-speech voice (Piper), with a DJ mode switch.
- Transitions matched by key and BPM.
- AI features use your own Claude access (bring your own API key, with a daily
  spending cap you set). Off unless you turn it on.

## Playback
- ReplayGain that also raises quiet tracks, with a limiter so nothing clips.
  Today it only turns loud tracks down (see Known issues in the README).
- Equalizer with presets.
- Gapless and crossfade on bitstream (surround) casts.
- NASRadio TV (the full-screen cast receiver) for macOS and Linux; today it is
  Windows only.

## Library
- Watch the music folder and pick up new files automatically.
- Browse by folder.
- Song ratings.
- Lyrics: an editor, lyrics read from the files' own tags, and more lookup
  sources as a fallback.
- Advanced library search filters.
- Album Editions phases 2 and 3 (see ALBUM_EDITIONS_SPEC.md).
- MusicBrainz submission phase 2 (see MUSICBRAINZ_SUBMISSION_SPEC.md).

## Sharing
- Export playlists (M3U8 and others; import already exists).
- Share what's playing, and export your stats.
- Share playlists with other users.

## Multi-user and parties
- "N listening now" badge and who is listening to what.
- A shared household queue any signed-in user can add to.
- Per-user listening stats and a household chart; listen-along.
- Finer permissions (who may add downloads). Per-user hiding of scan and
  maintenance controls is done.
- Sync groups (several devices playing in sync) exist in the Devices sheet;
  they need a proper test and polish.
- Party Mode v2: voting, vote-skip, fairness limits, an end-of-party summary.

## Podcasts
- Unified podcast episode model (built, behind the feature flag
  `PODCAST_UNIFIED_MODEL`; see PODCAST_REFACTOR_PLAN.md).

## Housekeeping
- Split `backend/app/routes.py` into blueprints (several areas already have
  their own: audiobooks, Wrapped, cast, party, settings, updates).
- Bump the `eventlet` pin so Python 3.13 works out of the box.

<!-- docs-reviewed-for: 1.4.20 -->
