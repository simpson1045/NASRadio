"""Audiobooks (Nov 24, 2026).

Books live under /audiobooks (a read-only mount, kept OUT of /music so the
music scanner never sees them), laid out Author/[Series/][NN - |Companion - ]
Title/<book>.m4b. Each book becomes ONE songs row with source_type='audiobook',
the same unification podcasts use, so streaming (/api/stream/<id>), chapters
(song_chapters + /api/songs/<id>/chapters) and the app's Song model all just
work. Every music list (albums, artists, songs, search, shuffles) already only
takes source_type='local', which is what keeps books out of the music world.

Next to the song:
  audiobooks          book facts the songs table has no room for (author,
                      narrator, series + book number, description, ...)
  audiobook_progress  where each USER is in each book. Per user on purpose:
                      songs.played_position (podcasts) is one shared value.

Each book also gets its own artist (author) and album (the book) rows because
songs requires them; the album carries the cover. Covers are copied to
artwork/audiobook_<album_id>.<ext>: every book's cover is called cover.jpg and
the artwork thumbnail cache is keyed by file name, so they'd all share one.
"""

import json
import os
import re
import shutil
import threading
import time

import eventlet
import eventlet.tpool
from flask import Blueprint, g, jsonify, request

from app import auth
from app.config import Config
from app.models import Database
from app.subprocess_helper import safe_subprocess_run

audiobooks_api = Blueprint("audiobooks", __name__)

AUDIOBOOKS_ROOT = os.environ.get("AUDIOBOOKS_PATH", "/audiobooks")
APP_BASE_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ARTWORK_DIR = os.path.join(APP_BASE_DIR, "artwork")

BOOK_EXTS = {".m4b", ".m4a", ".mp3", ".aac", ".ogg", ".opus", ".flac"}
COVER_NAMES = ("cover.jpg", "cover.jpeg", "cover.png", "folder.jpg", "folder.png")
FINISHED_TAIL_SEC = 60  # within the last minute counts as finished

_scan_lock = threading.Lock()
_scan_state = {"running": False, "started_at": None, "finished_at": None,
               "added": 0, "updated": 0, "unchanged": 0, "skipped": [], "errors": [],
               "missing": 0}


def _db():
    return Database(Config().DATABASE_URL)


# ── Schema ───────────────────────────────────────────────────────────────

_schema_ready = False


def ensure_schema(db=None):
    global _schema_ready
    if _schema_ready:
        return
    db = db or _db()
    conn = db.get_connection()
    cur = db.get_cursor(conn)
    try:
        cur.execute(
            """
            CREATE TABLE IF NOT EXISTS audiobooks (
                song_id       INTEGER PRIMARY KEY REFERENCES songs(id) ON DELETE CASCADE,
                author        TEXT,
                narrator      TEXT,
                series        TEXT,
                series_index  REAL,
                is_companion  BOOLEAN DEFAULT FALSE,
                subtitle      TEXT,
                description   TEXT,
                publisher     TEXT,
                year          INTEGER,
                genre         TEXT,
                asin          TEXT,
                folder        TEXT,
                file_mtime    DOUBLE PRECISION,
                missing       BOOLEAN DEFAULT FALSE,
                added_at      TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
                updated_at    TIMESTAMP DEFAULT CURRENT_TIMESTAMP
            )
            """
        )
        cur.execute(
            """
            CREATE TABLE IF NOT EXISTS audiobook_progress (
                user_id           INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
                song_id           INTEGER NOT NULL REFERENCES songs(id) ON DELETE CASCADE,
                position_seconds  INTEGER NOT NULL DEFAULT 0,
                finished          BOOLEAN NOT NULL DEFAULT FALSE,
                started_at        TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
                updated_at        TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
                PRIMARY KEY (user_id, song_id)
            )
            """
        )
        cur.execute(
            "CREATE INDEX IF NOT EXISTS idx_audiobook_progress_recent "
            "ON audiobook_progress(user_id, updated_at DESC)"
        )
        conn.commit()
        _schema_ready = True
    finally:
        conn.close()


# ── Scanner ──────────────────────────────────────────────────────────────

_PREFIX_RE = re.compile(r"^(?:(?P<num>\d+(?:\.\d+)?)\s*[-.]\s*|(?P<comp>companion)\s*-\s*)(?P<rest>.+)$",
                        re.IGNORECASE)


def _parse_folder(rel_dir):
    """Author/[Series/]Title folder -> (author, series, index, companion, title)."""
    parts = [p for p in rel_dir.replace("\\", "/").split("/") if p]
    author = parts[0] if parts else None
    series = parts[1] if len(parts) >= 3 else None
    leaf = parts[-1] if len(parts) >= 2 else None
    index, companion, title = None, False, leaf
    if leaf:
        m = _PREFIX_RE.match(leaf)
        if m:
            title = m.group("rest").strip()
            if m.group("comp"):
                companion = True
            else:
                index = float(m.group("num"))
    return author, series, index, companion, title


def _ffprobe(path):
    result = eventlet.tpool.execute(
        safe_subprocess_run,
        ["ffprobe", "-v", "error", "-print_format", "json",
         "-show_format", "-show_streams", "-show_chapters", path],
        timeout=90, capture_output=True, text=True,
    )
    if result.returncode != 0:
        raise RuntimeError((result.stderr or "ffprobe failed").strip()[:200])
    return json.loads(result.stdout or "{}")


def _tags(probe):
    """Format tags, case-insensitive (M4B tools disagree on SERIES vs series)."""
    return {str(k).lower(): str(v).strip() for k, v in
            ((probe.get("format") or {}).get("tags") or {}).items() if v is not None}


def _num(value):
    try:
        return float(str(value).split("/")[0].strip())
    except (TypeError, ValueError):
        return None


def _year(value):
    m = re.match(r"\s*(\d{4})", str(value or ""))
    return int(m.group(1)) if m else None


def _save_cover(book_dir, book_path, album_id):
    """Copy the folder cover (or extract the embedded one) to
    artwork/audiobook_<album_id>.<ext>; returns the artwork_path for albums."""
    os.makedirs(ARTWORK_DIR, exist_ok=True)
    for name in COVER_NAMES:
        src = os.path.join(book_dir, name)
        if os.path.isfile(src):
            ext = os.path.splitext(name)[1].lower().replace(".jpeg", ".jpg")
            dest_name = f"audiobook_{album_id}{ext}"
            eventlet.tpool.execute(shutil.copyfile, src, os.path.join(ARTWORK_DIR, dest_name))
            return dest_name
    dest_name = f"audiobook_{album_id}.jpg"
    dest = os.path.join(ARTWORK_DIR, dest_name)
    result = eventlet.tpool.execute(
        safe_subprocess_run,
        ["ffmpeg", "-v", "error", "-y", "-i", book_path, "-map", "0:v:0",
         "-frames:v", "1", dest],
        timeout=60, capture_output=True, text=True,
    )
    if result.returncode == 0 and os.path.isfile(dest):
        return dest_name
    return None


def _find_books(root):
    """[(book_dir, book_file, rel_dir)] — one audio file per folder = one book.
    A folder with several audio files (a book split into parts) is reported
    as skipped for now."""
    books, skipped = [], []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = sorted(d for d in dirnames if not d.startswith("."))
        audio = sorted(f for f in filenames
                       if not f.startswith(".") and os.path.splitext(f)[1].lower() in BOOK_EXTS)
        if not audio:
            continue
        rel = os.path.relpath(dirpath, root)
        if len(audio) == 1:
            books.append((dirpath, os.path.join(dirpath, audio[0]), rel))
        else:
            m4b = [f for f in audio if f.lower().endswith(".m4b")]
            if len(m4b) == 1:
                books.append((dirpath, os.path.join(dirpath, m4b[0]), rel))
            else:
                skipped.append(f"{rel} ({len(audio)} audio files: multi-part books not supported yet)")
    return books, skipped


def _upsert_book(db, book_dir, book_path, rel_dir, force=False):
    """Returns 'added' | 'updated' | 'unchanged'."""
    st = eventlet.tpool.execute(os.stat, book_path)
    conn = db.get_connection()
    cur = db.get_cursor(conn)
    try:
        cur.execute(
            "SELECT s.id, s.album_id, s.artist_id, a.file_mtime, s.file_size "
            "FROM songs s LEFT JOIN audiobooks a ON a.song_id = s.id "
            "WHERE s.file_path = %s",
            (book_path,),
        )
        existing = cur.fetchone()
        if (not force and existing and existing["file_mtime"] is not None
                and abs(existing["file_mtime"] - st.st_mtime) < 1
                and existing["file_size"] == st.st_size):
            cur.execute("UPDATE audiobooks SET missing = FALSE WHERE song_id = %s AND missing",
                        (existing["id"],))
            conn.commit()
            return "unchanged"
    finally:
        conn.close()

    probe = _ffprobe(book_path)
    tags = _tags(probe)
    fmt = probe.get("format") or {}
    audio = next((s for s in probe.get("streams") or [] if s.get("codec_type") == "audio"), {})

    f_author, f_series, f_index, companion, f_title = _parse_folder(rel_dir)
    # The top folder is the author. Tags can't be trusted for it: many files
    # put the NARRATOR in artist/album_artist (Harry Potter -> "Jim Dale").
    tag_artist = tags.get("album_artist") or tags.get("artist")
    author = f_author or tag_artist or "Unknown Author"
    # Folder titles are clean ("The Chalice of the Gods"); tag titles often
    # carry the series ("Percy Jackson and the Olympians: The Chalice of ...").
    title = f_title or tags.get("title") or os.path.splitext(os.path.basename(book_path))[0]
    series = tags.get("series") or tags.get("mvnm") or f_series
    index = None if companion else (_num(tags.get("part")) or _num(tags.get("mvin")) or f_index)
    narrator = tags.get("narrator") or tags.get("composer") or None
    if not narrator and tag_artist and author.lower() not in tag_artist.lower():
        narrator = tag_artist  # the artist tag held the narrator
    description = tags.get("description") or tags.get("comment") or tags.get("synopsis") or None
    duration = int(float(fmt.get("duration") or 0))
    bitrate = int(fmt.get("bit_rate") or 0) or None  # bits/s, like the music scanner

    conn = db.get_connection()
    cur = db.get_cursor(conn)
    try:
        cur.execute("SELECT id FROM artists WHERE name = %s ORDER BY id LIMIT 1", (author,))
        row = cur.fetchone()
        if row:
            artist_id = row["id"]
        else:
            cur.execute("INSERT INTO artists (name) VALUES (%s) RETURNING id", (author,))
            artist_id = cur.fetchone()["id"]

        if existing:
            album_id = existing["album_id"]
            cur.execute("UPDATE albums SET title = %s, artist_id = %s WHERE id = %s",
                        (title, artist_id, album_id))
        else:
            cur.execute("INSERT INTO albums (artist_id, title) VALUES (%s, %s) RETURNING id",
                        (artist_id, title))
            album_id = cur.fetchone()["id"]

        cur.execute(
            """
            INSERT INTO songs (title, artist_id, album_id, track_number, disc_number,
                               duration, file_path, file_size, bitrate, audio_codec,
                               audio_channels, source_type)
            VALUES (%s, %s, %s, 1, 1, %s, %s, %s, %s, %s, %s, 'audiobook')
            ON CONFLICT (file_path) DO UPDATE SET
                title = EXCLUDED.title, artist_id = EXCLUDED.artist_id,
                album_id = EXCLUDED.album_id, duration = EXCLUDED.duration,
                file_size = EXCLUDED.file_size, bitrate = EXCLUDED.bitrate,
                audio_codec = EXCLUDED.audio_codec, audio_channels = EXCLUDED.audio_channels,
                source_type = 'audiobook'
            RETURNING id
            """,
            (title, artist_id, album_id, duration, book_path, st.st_size, bitrate,
             audio.get("codec_name"), audio.get("channels")),
        )
        song_id = cur.fetchone()["id"]

        cur.execute(
            """
            INSERT INTO audiobooks (song_id, author, narrator, series, series_index,
                                    is_companion, subtitle, description, publisher, year,
                                    genre, asin, folder, file_mtime, missing, updated_at)
            VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, FALSE, NOW())
            ON CONFLICT (song_id) DO UPDATE SET
                author = EXCLUDED.author, narrator = EXCLUDED.narrator,
                series = EXCLUDED.series, series_index = EXCLUDED.series_index,
                is_companion = EXCLUDED.is_companion, subtitle = EXCLUDED.subtitle,
                description = EXCLUDED.description, publisher = EXCLUDED.publisher,
                year = EXCLUDED.year, genre = EXCLUDED.genre, asin = EXCLUDED.asin,
                folder = EXCLUDED.folder, file_mtime = EXCLUDED.file_mtime,
                missing = FALSE, updated_at = NOW()
            """,
            (song_id, author, narrator, series, index, companion, tags.get("subtitle"),
             description, tags.get("publisher"), _year(tags.get("date") or tags.get("year")),
             tags.get("genre"), tags.get("audible_asin") or tags.get("asin"), rel_dir,
             st.st_mtime),
        )

        cur.execute("DELETE FROM song_chapters WHERE song_id = %s", (song_id,))
        chapters = probe.get("chapters") or []
        for i, ch in enumerate(chapters):
            start = int(float(ch.get("start_time") or 0))
            end = int(float(ch.get("end_time") or 0)) or None
            ch_title = ((ch.get("tags") or {}).get("title") or f"Chapter {i + 1}").strip()
            cur.execute(
                "INSERT INTO song_chapters (song_id, order_index, start_time_seconds, "
                "end_time_seconds, title, source) VALUES (%s, %s, %s, %s, %s, 'audiobook')",
                (song_id, i, start, end, ch_title),
            )
        conn.commit()
    finally:
        conn.close()

    try:
        artwork_path = _save_cover(book_dir, book_path, album_id)
    except Exception as e:
        artwork_path = None
        print(f"⚠️ [audiobooks] cover for {rel_dir}: {e}")
    if artwork_path:
        conn = db.get_connection()
        cur = db.get_cursor(conn)
        try:
            cur.execute("UPDATE albums SET artwork_path = %s WHERE id = %s",
                        (artwork_path, album_id))
            conn.commit()
        finally:
            conn.close()

    print(f"📚 [audiobooks] {'updated' if existing else 'added'}: {author} — {title} "
          f"({duration // 3600}h{(duration % 3600) // 60:02d}m, {len(chapters)} chapters)")
    return "updated" if existing else "added"


def scan_audiobooks(force=False):
    """Scan AUDIOBOOKS_ROOT. Unchanged files (same size + mtime) are skipped,
    so a rescan is cheap. Books whose file disappeared are marked missing,
    never deleted (progress survives a re-download)."""
    if not _scan_lock.acquire(blocking=False):
        return False
    try:
        _scan_state.update(running=True, started_at=time.time(), finished_at=None,
                           added=0, updated=0, unchanged=0, skipped=[], errors=[], missing=0)
        if not os.path.isdir(AUDIOBOOKS_ROOT):
            _scan_state["errors"].append(f"{AUDIOBOOKS_ROOT} is not mounted")
            return True
        db = _db()
        ensure_schema(db)
        books, skipped = eventlet.tpool.execute(_find_books, AUDIOBOOKS_ROOT)
        _scan_state["skipped"] = skipped
        seen = set()
        for book_dir, book_path, rel_dir in books:
            seen.add(book_path)
            try:
                _scan_state[_upsert_book(db, book_dir, book_path, rel_dir, force)] += 1
            except Exception as e:
                print(f"❌ [audiobooks] {rel_dir}: {e}")
                _scan_state["errors"].append(f"{rel_dir}: {e}")
            eventlet.sleep(0)
        conn = db.get_connection()
        cur = db.get_cursor(conn)
        try:
            cur.execute("SELECT s.id, s.file_path FROM songs s JOIN audiobooks a ON a.song_id = s.id "
                        "WHERE NOT a.missing")
            gone = [r["id"] for r in cur.fetchall() if r["file_path"] not in seen]
            if gone:
                cur.execute("UPDATE audiobooks SET missing = TRUE WHERE song_id = ANY(%s)", (gone,))
            conn.commit()
            _scan_state["missing"] = len(gone)
        finally:
            conn.close()
        print(f"📚 [audiobooks] scan done: {_scan_state['added']} added, {_scan_state['updated']} "
              f"updated, {_scan_state['unchanged']} unchanged, {len(skipped)} skipped, "
              f"{len(_scan_state['errors'])} errors, {_scan_state['missing']} missing")
        return True
    finally:
        _scan_state["running"] = False
        _scan_state["finished_at"] = time.time()
        _scan_lock.release()


def start_background_scan(delay=0, force=False):
    eventlet.spawn_after(delay, scan_audiobooks, force)


# ── API ──────────────────────────────────────────────────────────────────

@audiobooks_api.before_request
def _audiobooks_gate():
    if request.method == "OPTIONS":
        return None
    token = auth.extract_bearer_token()
    if not token:
        return jsonify({"error": "Authentication required"}), 401
    user, scope = auth.resolve_token(token)
    if not user or scope != "full":
        return jsonify({"error": "Full authentication required"}), 401
    g.user = user
    return None


_BOOK_SELECT = """
    SELECT s.id, s.title, s.artist_id, ar.name AS artist_name, s.album_id,
           al.title AS album_title, s.duration, s.file_path, s.file_size, s.bitrate,
           s.audio_codec, s.audio_channels, s.source_type, s.track_number, s.disc_number,
           b.author, b.narrator, b.series, b.series_index, b.is_companion, b.subtitle,
           b.description, b.publisher, b.year, b.genre, b.added_at,
           COALESCE(p.position_seconds, 0) AS position_seconds,
           COALESCE(p.finished, FALSE) AS finished, p.updated_at AS progress_at,
           (SELECT COUNT(*) FROM song_chapters c WHERE c.song_id = s.id) AS chapter_count
      FROM audiobooks b
      JOIN songs s ON s.id = b.song_id
      JOIN artists ar ON ar.id = s.artist_id
      JOIN albums al ON al.id = s.album_id
      LEFT JOIN audiobook_progress p ON p.song_id = s.id AND p.user_id = %s
"""


def _book_json(r):
    """Song-shaped JSON (the app's Song.fromJson reads it as-is) plus a
    'book' block. played_position is THIS user's spot."""
    return {
        "id": r["id"], "title": r["title"], "artist_id": r["artist_id"],
        "artist_name": r["artist_name"], "album_id": r["album_id"],
        "album_title": r["album_title"], "duration": r["duration"],
        "file_path": r["file_path"], "file_size": r["file_size"], "bitrate": r["bitrate"],
        "audio_codec": r["audio_codec"], "audio_channels": r["audio_channels"],
        "track_number": r["track_number"], "disc_number": r["disc_number"],
        "source_type": "audiobook",
        "played_position": r["position_seconds"],
        "is_completed": bool(r["finished"]),
        "book": {
            "author": r["author"], "narrator": r["narrator"], "series": r["series"],
            "series_index": r["series_index"], "is_companion": bool(r["is_companion"]),
            "subtitle": r["subtitle"], "description": r["description"],
            "publisher": r["publisher"], "year": r["year"], "genre": r["genre"],
            "chapter_count": r["chapter_count"],
            "added_at": r["added_at"].isoformat() if r["added_at"] else None,
            "progress_at": r["progress_at"].isoformat() if r["progress_at"] else None,
        },
    }


@audiobooks_api.route("/api/audiobooks", methods=["GET"])
def list_audiobooks():
    ensure_schema()
    db = _db()
    conn = db.get_connection()
    cur = db.get_cursor(conn)
    try:
        cur.execute(
            _BOOK_SELECT + """
             WHERE NOT b.missing
             ORDER BY lower(b.author), lower(COALESCE(b.series, '')),
                      b.is_companion, b.series_index NULLS LAST, lower(s.title)
            """,
            (g.user["id"],),
        )
        books = [_book_json(r) for r in cur.fetchall()]
    finally:
        conn.close()
    cont = sorted((b for b in books
                   if b["book"]["progress_at"] and not b["is_completed"] and b["played_position"] > 0),
                  key=lambda b: b["book"]["progress_at"], reverse=True)
    return jsonify({"books": books, "continue": [b["id"] for b in cont],
                    "scan": {**{k: v for k, v in _scan_state.items() if k != "errors"},
                             "errors": len(_scan_state["errors"])}})


@audiobooks_api.route("/api/audiobooks/<int:song_id>", methods=["GET"])
def get_audiobook(song_id):
    ensure_schema()
    db = _db()
    conn = db.get_connection()
    cur = db.get_cursor(conn)
    try:
        cur.execute(_BOOK_SELECT + " WHERE s.id = %s", (g.user["id"], song_id))
        row = cur.fetchone()
        if not row:
            return jsonify({"error": "Book not found"}), 404
        cur.execute(
            "SELECT order_index, start_time_seconds, end_time_seconds, title "
            "FROM song_chapters WHERE song_id = %s ORDER BY order_index",
            (song_id,),
        )
        chapters = [dict(c) for c in cur.fetchall()]
    finally:
        conn.close()
    return jsonify({"book": _book_json(row), "chapters": chapters})


@audiobooks_api.route("/api/audiobooks/<int:song_id>/progress", methods=["POST"])
def save_progress(song_id):
    """{position: seconds, finished?: bool}. Sent every few seconds while a
    book plays; finished flips on automatically in the last minute."""
    ensure_schema()
    data = request.get_json(silent=True) or {}
    try:
        position = max(0, int(float(data.get("position", 0))))
    except (TypeError, ValueError):
        return jsonify({"error": "position must be a number"}), 400
    db = _db()
    conn = db.get_connection()
    cur = db.get_cursor(conn)
    try:
        cur.execute("SELECT duration FROM songs WHERE id = %s AND source_type = 'audiobook'",
                    (song_id,))
        row = cur.fetchone()
        if not row:
            return jsonify({"error": "Book not found"}), 404
        duration = row["duration"] or 0
        if "finished" in data:
            finished = bool(data.get("finished"))
        else:
            finished = duration > 0 and position >= duration - FINISHED_TAIL_SEC
        if finished and data.get("finished") is True:
            position = duration
        cur.execute(
            """
            INSERT INTO audiobook_progress (user_id, song_id, position_seconds, finished, updated_at)
            VALUES (%s, %s, %s, %s, NOW())
            ON CONFLICT (user_id, song_id) DO UPDATE SET
                position_seconds = EXCLUDED.position_seconds,
                finished = EXCLUDED.finished, updated_at = NOW()
            """,
            (g.user["id"], song_id, position, finished),
        )
        conn.commit()
    finally:
        conn.close()
    return jsonify({"ok": True, "position": position, "finished": finished})


@audiobooks_api.route("/api/audiobooks/<int:song_id>/progress", methods=["DELETE"])
def reset_progress(song_id):
    """Start the book over (also takes it off Continue listening)."""
    ensure_schema()
    db = _db()
    conn = db.get_connection()
    cur = db.get_cursor(conn)
    try:
        cur.execute("DELETE FROM audiobook_progress WHERE user_id = %s AND song_id = %s",
                    (g.user["id"], song_id))
        conn.commit()
    finally:
        conn.close()
    return jsonify({"ok": True})


@audiobooks_api.route("/api/audiobooks/scan", methods=["POST"])
def scan_now():
    if g.user.get("role") != "admin":
        return jsonify({"error": "Admin only"}), 403
    if _scan_state["running"]:
        return jsonify({"started": False, "running": True})
    force = request.args.get("force") == "1"
    start_background_scan(force=force)
    return jsonify({"started": True, "force": force})


@audiobooks_api.route("/api/audiobooks/scan", methods=["GET"])
def scan_status():
    return jsonify(_scan_state)
