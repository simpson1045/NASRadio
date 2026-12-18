<div align="center">

# 🎵 NASRadio

**Like Spotify. Minus the subscription.**

[![Latest release](https://img.shields.io/github/v/release/simpson1045/NASRadio?label=release&color=00d4ff)](https://github.com/simpson1045/NASRadio/releases)
[![License: MIT](https://img.shields.io/badge/license-MIT-yellow.svg)](LICENSE)
[![Sponsor](https://img.shields.io/badge/sponsor-%E2%99%A5-ea4aaa?logo=githubsponsors&logoColor=white)](https://github.com/sponsors/simpson1045)
![Docker](https://img.shields.io/badge/Docker-2496ED?logo=docker&logoColor=white)
![Android](https://img.shields.io/badge/Android-3DDC84?logo=android&logoColor=white)
![Windows](https://img.shields.io/badge/Windows-0078D4?logo=data%3Aimage%2Fsvg%2Bxml%3Bbase64%2CPHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAyNCAyNCI%2BPHBhdGggZmlsbD0id2hpdGUiIGQ9Ik0wIDMuNCA5LjggMnY5LjVIMHptMTEtMS42TDI0IDB2MTEuNUgxMXpNMCAxMi41aDkuOFYyMkwwIDIwLjZ6bTExIDBoMTNWMjRsLTEzLTEuOHoiLz48L3N2Zz4%3D)
![macOS](https://img.shields.io/badge/macOS-000000?logo=apple&logoColor=white)
![Linux](https://img.shields.io/badge/Linux-FCC624?logo=linux&logoColor=black)
![Flutter](https://img.shields.io/badge/app-Flutter-02569B?logo=flutter&logoColor=white)
![Python](https://img.shields.io/badge/backend-Python-3776AB?logo=python&logoColor=white)

</div>

Self-hosted music server and player for your own library. Point it at a folder
of music, and your Android phones and TVs, your Windows, macOS and Linux
computers, and any Chromecast in the house get a full-featured player:
artists, albums, playlists, audiobooks, podcasts, internet radio, lyrics,
Android Auto, offline downloads and a yearly Wrapped, all streaming from your
hardware. An iPhone and iPad app is on the [roadmap](ROADMAP.md).

> [!NOTE]
> NASRadio is a Python backend (Flask, PostgreSQL) plus a Flutter app. It was
> built for one household's 40,000-track library and is being opened up so
> others can run it. Expect rough edges around the parts that were never
> exercised outside that one install, and please report them.

---

## ✨ Features

### 💿 Library
- Scans MP3, FLAC, M4A, AAC, OGG, Opus, WAV, WavPack, APE, AIFF, DSF and DFF.
- Artists, albums, genres, years, recently added and most played, with
  embedded and folder artwork plus Last.fm and fanart.tv lookups.
- Album editions and grouping, artist and album merge tools, duplicate review,
  folder exclusions.
- Full artist discographies from MusicBrainz, including releases you do not
  own yet.
- 🤝 **Give back to MusicBrainz:** when you own a release MusicBrainz doesn't
  have yet, the built-in submission tool pre-fills the entry from your own
  files, so adding it takes a few clicks. A **MusicBrainz gaps** screen also
  lists the Dolby Atmos and 5.1 albums you own that MusicBrainz doesn't show in
  that format yet. MusicBrainz is a free, open music database built by fans,
  and every release you add makes the data better for music lovers everywhere,
  NASRadio users included. Do your part! 🎶
- Surround and Dolby Atmos detection with badges, HDCD detection, and spectral
  analysis that flags lossy files masquerading as lossless.
- AcoustID fingerprinting for untagged files, waveform seek bars, per-track
  chapters from YouTube.
- **Editions Available:** album pages list every edition MusicBrainz knows about
  (Dolby Atmos, 5.1, SACD, hi-res, Japan, vinyl, remasters) and check off the
  ones you own; albums show their original year ("1986 - Remastered 2014").
- **Smart importing:** picks the matching MusicBrainz release for you by
  comparing your files with every release (track count, lengths, bit depth,
  source), and you can add music from any phone or PC by uploading files or
  folders.
- **Cover art** from the Cover Art Archive and Apple Music (official digital
  art, often 3000 px), served to each screen at a size that fits it.
- Playlists with missing songs get a **"Get this song"** button, and missing
  songs fill in on their own after an import.

### 🎧 Playback
- Gapless albums, crossfade, volume leveling for overly loud tracks (see
  [Known issues](#-known-issues)), playback speed, queue, favorites,
  playlists with import from Spotify and M3U8, synced lyrics.
- 🔀 Shuffle that spreads each artist through the queue, 👎 **Not now** to rest
  a song without unliking it, and 🔂 **Repeat once** (long-press Repeat).
- Streams originals on the LAN and pre-transcoded AAC on mobile data.
- Your spot in a song follows you between devices and survives restarts.
- 📺 Chromecast with a custom receiver (now-playing screen, lyrics, party mode
  QR), plus a headless cast mode where the server itself casts to a TV and can
  drive a Denon/Marantz receiver for voice-assistant and automation setups.
- 🖥️ **NASRadio TV:** a full-screen cast receiver for a Windows PC connected to a
  TV, with optional mpv playback that bitstreams Dolby Atmos and DTS to an AV
  receiver.
- Remote control of one device from another, and multi-user accounts with
  admin and user roles.

### 🚗 Phone and car (Android)
- **Android Auto:** playlists, albums, stations, search, Google Assistant voice
  requests, Up Next, and a resume card for what you were playing.
- **Offline listening:** download playlists and albums in a compact Opus
  format; the next stretch of your queue is pre-loaded for dead zones, and with
  no signal the car and phone browse what's on the phone.
- ⏰ **Wake-up alarms** that play your music, with a ring log and catch-up after
  a phone restart.
- 🎤 Song recognition, and a home-screen widget that follows the music.

### 📚 Audiobooks
- A Books tab with Continue listening, authors and series in order, and a
  page per book (narrator, series, chapters, progress).
- Progress is saved on the server, so every device resumes in the same spot.
- Book controls: skip back 10 / forward 30, chapter skip, its own speed, and
  a chapter scrubber. Books stay out of your music stats and shuffles.
- Android downloads the book you're on (and the next in the series) on Wi-Fi.

### 🎁 NASRadio Wrapped
- Your year in music as a deck of cards: minutes listened, top artists, songs
  and albums, biggest month and day, what you had on repeat, decades, genres
  and new discoveries. Each card plays a clip, and any card can be shared as
  a picture.

### 📻 Podcasts and radio
- RSS subscriptions with downloads, chapters, OPML import and export, Podcast
  Index search, and an optional recommendation sidecar.
- Internet radio station directory with live now-playing metadata.

### 🔌 Optional integrations
- Prowlarr search, Transmission downloads and an import queue that files
  finished downloads into the library; Lidarr lookups.
- Essentia analysis sidecar: genres, mood, BPM, key and ReplayGain per track.
- Transcode sidecar that pre-bakes mobile AAC copies.
- Last.fm scrobbling, Spotify play counts and history, weather alerts.

---

## 📋 Requirements

- A Linux host with Docker and Docker Compose. Any NAS that runs Docker is fine.
- Your music in a folder that host can see.
- A client: Android phone or TV, Windows, macOS (Intel or Apple Silicon) or
  Linux (x64).

> [!IMPORTANT]
> The Essentia analysis sidecar is x86-64 only (no ARM build yet). The Linux
> app needs libmpv: `sudo apt install libmpv2` on Ubuntu, Debian or Mint.

Prowlarr, Transmission, Lidarr, Spotify and the other integrations are optional
and are configured from inside the app.

## 📦 Download

Prebuilt apps are on the [Releases page](https://github.com/simpson1045/NASRadio/releases):

| File | For | How |
|---|---|---|
| `nasradio-android.apk` | 📱 Phones and Android TV | Install the APK |
| `nasradio-windows.zip` | 🪟 Windows | Unzip and run `nasradio.exe` |
| `NASRadio-macos.dmg` | 🍎 macOS (universal) | Open it and drag NASRadio to Applications |
| `nasradio-linux.tar.xz` | 🐧 Linux x64 | Install libmpv, extract into its own folder, run `nasradio` |
| `nasradio-server-<version>.zip` | 🐳 The server | Docker files (see Quick start) |
| `nasradio-bundle-<version>.zip` | 🎁 Everything | All of the above in one download |

> [!WARNING]
> The macOS app isn't signed by Apple. The first time, right-click the app and
> choose **Open**.

> [!TIP]
> After the first install, the apps update themselves: your server fetches new
> releases from GitHub and every device gets an update banner.

## 🚀 Quick start (Docker)

```bash
git clone https://github.com/simpson1045/NASRadio.git
cd NASRadio
cp .env.example .env        # set MUSIC_DIR; everything else is optional
docker compose up -d        # Postgres + backend on port 5002
```

Add the analysis sidecars when you want them (they are heavier and x86-64 only):

```bash
docker compose --profile analysis up -d
```

Then install the app and open it:

1. The app asks for your server address. Enter `http://<host>:5002` and press
   **Test**, then **Continue**.
2. A fresh server has no accounts. Create the admin account.
3. The setup wizard walks through the music folder, optional download stack,
   metadata APIs, public address and living-room devices. Every page has a
   **Test** button and every page can be skipped. Finish with **Scan library**.

> [!TIP]
> Everything the wizard sets is also under **Settings → Integrations** (admin
> only) and takes effect immediately without a restart. Values in `.env` are
> the fallback; values saved in the app override them.

## 🛠️ Running without Docker

You need Python 3.12, PostgreSQL 15 or newer, and ffmpeg on the path
(plus `fpcalc` from chromaprint for AcoustID and `wavpack` for WV imports).

```bash
createuser nasradio -P && createdb -O nasradio nasradio
cd backend
python -m venv venv && . venv/bin/activate      # venv\Scripts\activate on Windows
pip install -r requirements.txt
cp .env.example .env                            # DATABASE_URL and MUSIC_LIBRARY_PATH at minimum
mkdir -p logs data
python run.py
```

The schema is created on first start. The API listens on port 5002; then
follow the same first-run steps in the app. Python 3.13 works if you upgrade
`eventlet` to 0.41 or newer.

## 📱 The app

The Flutter project is in `frontend/`. With the Flutter SDK installed:

```bash
cd frontend
flutter pub get
flutter run -d windows        # or an Android device / emulator
flutter build apk --release   # Android
flutter build windows         # Windows
```

Release builds should be signed with your own keystore; see
`frontend/android/app/build.gradle.kts`.

## 🧩 How it fits together

```
frontend/            Flutter app (phone, TV layout, Windows/macOS/Linux desktop)
tv-app/              NASRadio TV, the full-screen cast receiver for a Windows PC
backend/app/         Flask API, Socket.IO, scanner, cast sender, party mode ...
backend/app/settings.py   the settings schema (env name, default, type, help)
backend/cast/        Chromecast custom receiver (HTML/JS served by the backend)
backend/docker/      Essentia and transcode sidecars
backend/recommender/ optional podcast recommender sidecar
docker-compose.yml   the whole stack
```

Settings resolve in this order: value saved in the app, then `.env`, then the
default in `backend/app/settings.py`. Adding a setting there is enough for it
to appear in the wizard and in **Settings → Integrations**.

<details>
<summary>🔐 How authentication works</summary>

Authentication is stateless signed tokens. Every API route needs one except
`/api/ping`, login and the first-run setup endpoints. Media URLs carry a
read-only token so players, image loaders and Chromecast can fetch them
directly without being able to reach the rest of the API.

</details>

## 🧪 Tests

```bash
cd frontend && flutter test                      # widget tests
NASRADIO_TEST_BACKEND=http://127.0.0.1:5002 flutter test   # plus the live first-run flow, against an EMPTY database
```

## 🐛 Known issues

- **ReplayGain only turns tracks down.** Loud tracks get quieter, but quiet
  ones are hardly ever raised: phones can't play above 100% volume, the
  desktop players only allow a small boost, and a clipping guard blocks most
  of the rest. The fix (raise quiet tracks with a limiter, the way the big
  streaming services do) is on the [roadmap](ROADMAP.md).

## 💬 Bug reports, ideas and contributions

- 🐞 **Found a bug?** [Report it here](https://github.com/simpson1045/NASRadio/issues/new?template=bug_report.md):
  what you did, what happened, and what you expected.
- 💡 **Got an idea?** [Suggest a feature](https://github.com/simpson1045/NASRadio/issues/new?template=feature_request.md),
  or see what's already planned on the [roadmap](ROADMAP.md). 🗺️
- 🤝 **Want to pitch in?** Contributions from fellow programmers are very
  welcome, big or small. [CONTRIBUTING.md](CONTRIBUTING.md) covers setup, the
  code layout and how to send a change.

## 💖 Support the project

NASRadio is free and always will be. If it's earned a spot in your day and you
feel like saying thanks, you can [sponsor its development](https://github.com/sponsors/simpson1045)
with a one-time tip or a monthly amount, whatever feels right. It's completely
optional: a ⭐ on the repo, a bug report or a good idea helps just as much.

## 🎬 Movies and shows too?

> [!TIP]
> Like NASRadio, but wish it played movies and shows? Check out
> **[NASCinema](https://github.com/simpson1045/NASCinema)**, its sibling for your
> own video library.

## 📜 License

MIT. See [LICENSE](LICENSE).

<!-- docs-reviewed-for: 1.4.20 -->
