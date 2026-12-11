"""
NASRadio Wrapped: the year in listening (Dec 3, 2026; a long-standing TODO).

GET /api/wrapped/<year> computes every card on the server from play_history
(music the apps report via /api/track-play, and since Dec 3, 2026 also the
casts the server runs itself), spotify_plays (the imported 10-year Spotify
history, used for "new to you" and the Spotify -> NASRadio story) and
audiobook_progress. play_history is single-user (no user_id) and stores UTC,
so every day/month/hour is converted to Pacific time first.
"""

from flask import Blueprint, g, jsonify, request

from app import auth
from app.config import Config
from app.models import Database

wrapped_api = Blueprint("wrapped", __name__)
_config = Config()
TZ = "America/Los_Angeles"

# Music plays in the year, with Pacific-time stamps and how much was heard.
# A play that starts under 5 s after the previous one doesn't count: that's
# rapid skipping, or a machine burst (May 27, 2026, 10:12-10:59: 1,428
# "plays" 0.7 s apart, which made it the "biggest day" by 7x).
_PLAYS = f"""
    WITH p0 AS (
        SELECT ph.song_id, s.title, s.artist_id, s.album_id, COALESCE(s.duration, 0) AS duration,
               ph.completed, ph.completion_percentage AS pct,
               (ph.played_at AT TIME ZONE 'UTC') AT TIME ZONE '{TZ}' AS t,
               ph.played_at - lag(ph.played_at) OVER (ORDER BY ph.played_at) AS gap
          FROM play_history ph
          JOIN songs s ON s.id = ph.song_id
         WHERE COALESCE(s.source_type, 'local') = 'local'
    ),
    p AS (SELECT * FROM p0 WHERE gap IS NULL OR gap >= interval '5 seconds'),
    y AS (SELECT * FROM p WHERE t >= make_date(%(year)s, 1, 1)
                            AND t < make_date(%(year)s + 1, 1, 1))
"""


@wrapped_api.before_request
def _wrapped_gate():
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


def _rows(cur, sql, args):
    cur.execute(_PLAYS + sql, args)
    return cur.fetchall()


@wrapped_api.route("/api/wrapped/<int:year>", methods=["GET"])
def wrapped(year):
    db = Database(_config.DATABASE_URL)
    conn = db.get_connection()
    try:
        cur = db.get_cursor(conn)
        a = {"year": year}

        tot = _rows(cur, """
            SELECT count(*) AS plays,
                   count(*) FILTER (WHERE completed = 1) AS completed,
                   count(DISTINCT song_id) AS songs,
                   count(DISTINCT artist_id) AS artists,
                   count(DISTINCT album_id) AS albums,
                   round(sum(duration * GREATEST(pct, 0) / 100.0) / 60.0) AS minutes,
                   min(t) AS first_play
              FROM y""", {"year": year})[0]
        a["totals"] = {
            "plays": tot["plays"], "completed": tot["completed"], "songs": tot["songs"],
            "artists": tot["artists"], "albums": tot["albums"],
            "minutes": int(tot["minutes"] or 0),
            "first_play": tot["first_play"].isoformat() if tot["first_play"] else None,
        }
        if not tot["plays"]:
            return jsonify(a)

        a["top_songs"] = [dict(r) for r in _rows(cur, """
            SELECT y.song_id, y.title, ar.name AS artist, y.album_id, count(*) AS plays
              FROM y JOIN artists ar ON ar.id = y.artist_id
             GROUP BY y.song_id, y.title, ar.name, y.album_id
             ORDER BY plays DESC, max(y.t) DESC LIMIT 5""", {"year": year})]

        a["top_artists"] = [dict(r) for r in _rows(cur, """
            SELECT y.artist_id, ar.name, count(*) AS plays, count(DISTINCT y.song_id) AS songs,
                   round(sum(y.duration * GREATEST(y.pct, 0) / 100.0) / 60.0)::int AS minutes,
                   (SELECT array_agg(z.song_id ORDER BY z.n DESC) FROM (SELECT y2.song_id, count(*) AS n FROM y y2 WHERE y2.artist_id = y.artist_id GROUP BY y2.song_id ORDER BY n DESC LIMIT 6) z) AS top_song_ids
              FROM y JOIN artists ar ON ar.id = y.artist_id
             WHERE ar.name <> 'Various Artists'
             GROUP BY y.artist_id, ar.name
             ORDER BY plays DESC LIMIT 5""", {"year": year})]

        a["top_albums"] = [dict(r) for r in _rows(cur, """
            SELECT y.album_id, al.title, ar.name AS artist, count(*) AS plays,
                   COALESCE(al.original_year, al.year) AS year,
                   (SELECT array_agg(z.song_id ORDER BY z.n DESC) FROM (SELECT y2.song_id, count(*) AS n FROM y y2 WHERE y2.album_id = y.album_id GROUP BY y2.song_id ORDER BY n DESC LIMIT 6) z) AS top_song_ids
              FROM y JOIN albums al ON al.id = y.album_id JOIN artists ar ON ar.id = al.artist_id
             GROUP BY y.album_id, al.title, ar.name, al.original_year, al.year
             ORDER BY plays DESC LIMIT 5""", {"year": year})]

        months = {int(r["m"]): r for r in _rows(cur, """
            SELECT m.*, (SELECT array_agg(z.song_id ORDER BY z.n DESC) FROM (SELECT y2.song_id, count(*) AS n FROM y y2 WHERE extract(month FROM y2.t) = m.m GROUP BY y2.song_id ORDER BY n DESC LIMIT 6) z) AS top_song_ids
              FROM (SELECT extract(month FROM t) AS m, count(*) AS plays,
                           round(sum(duration * GREATEST(pct, 0) / 100.0) / 60.0)::int AS minutes
                      FROM y GROUP BY 1) m""", {"year": year})}
        a["months"] = [{"month": m, "plays": months[m]["plays"] if m in months else 0,
                        "minutes": months[m]["minutes"] if m in months else 0,
                        "top_song_ids": months[m]["top_song_ids"] if m in months else None}
                       for m in range(1, 13)]

        day = _rows(cur, """
            SELECT t::date AS d, count(*) AS plays FROM y GROUP BY 1
             ORDER BY plays DESC LIMIT 1""", {"year": year})[0]
        day_artist = _rows(cur, """
            SELECT ar.name, count(*) AS plays FROM y JOIN artists ar ON ar.id = y.artist_id
             WHERE y.t::date = %(d)s GROUP BY ar.name ORDER BY plays DESC LIMIT 1""",
                           {"year": year, "d": day["d"]})
        day_song = _rows(cur, """
            SELECT song_id FROM y WHERE t::date = %(d)s GROUP BY song_id
             ORDER BY count(*) DESC LIMIT 1""", {"year": year, "d": day["d"]})
        a["biggest_day"] = {"date": day["d"].isoformat(), "plays": day["plays"],
                            "top_artist": day_artist[0]["name"] if day_artist else None,
                            "top_song_id": day_song[0]["song_id"] if day_song else None}

        rep = _rows(cur, """
            SELECT y.song_id, y.title, ar.name AS artist, y.album_id, t::date AS d, count(*) AS plays
              FROM y JOIN artists ar ON ar.id = y.artist_id
             GROUP BY y.song_id, y.title, ar.name, y.album_id, t::date
             ORDER BY plays DESC LIMIT 1""", {"year": year})
        if rep and rep[0]["plays"] > 1:
            r = rep[0]
            a["on_repeat"] = {"song_id": r["song_id"], "title": r["title"], "artist": r["artist"],
                              "album_id": r["album_id"],
                              "date": r["d"].isoformat(), "plays": r["plays"]}

        hours = {int(r["h"]): r["plays"] for r in _rows(cur, """
            SELECT extract(hour FROM t) AS h, count(*) AS plays FROM y GROUP BY 1""",
                                                      {"year": year})}
        a["hours"] = [hours.get(h, 0) for h in range(24)]

        a["decades"] = [dict(r) for r in _rows(cur, """
            SELECT d.*, (SELECT array_agg(z.song_id ORDER BY z.n DESC) FROM (SELECT y2.song_id, count(*) AS n FROM y y2 JOIN albums al2 ON al2.id = y2.album_id WHERE COALESCE(al2.original_year, al2.year) / 10 * 10 = d.decade GROUP BY y2.song_id ORDER BY n DESC LIMIT 6) z) AS top_song_ids
              FROM (SELECT (COALESCE(al.original_year, al.year) / 10 * 10) AS decade, count(*) AS plays
                      FROM y JOIN albums al ON al.id = y.album_id
                     WHERE COALESCE(al.original_year, al.year) BETWEEN 1900 AND %(year)s
                     GROUP BY 1) d
             ORDER BY plays DESC LIMIT 5""", {"year": year})]

        a["genres"] = [dict(r) for r in _rows(cur, """
            SELECT g.genre, count(*) AS plays
              FROM y JOIN albums al ON al.id = y.album_id,
                   unnest(al.genres[1:1]) AS g(genre)
             GROUP BY g.genre ORDER BY plays DESC LIMIT 5""", {"year": year})]

        # New to you: never played before this year here, and never on
        # Spotify in the 10 years of imported history.
        new = _rows(cur, """
            SELECT y.artist_id, ar.name, count(*) AS plays,
                   (SELECT array_agg(z.song_id ORDER BY z.n DESC) FROM (SELECT y2.song_id, count(*) AS n FROM y y2 WHERE y2.artist_id = y.artist_id GROUP BY y2.song_id ORDER BY n DESC LIMIT 6) z) AS top_song_ids
              FROM y JOIN artists ar ON ar.id = y.artist_id
             WHERE ar.name <> 'Various Artists'
               AND NOT EXISTS (SELECT 1 FROM p WHERE p.artist_id = y.artist_id
                                AND p.t < make_date(%(year)s, 1, 1))
               AND NOT EXISTS (SELECT 1 FROM spotify_plays sp
                                WHERE lower(sp.artist_name) = lower(ar.name))
             GROUP BY y.artist_id, ar.name ORDER BY plays DESC""", {"year": year})
        a["new_artists"] = {"count": len(new), "top": [dict(r) for r in new[:5]]}

        cur.execute(f"""
            SELECT count(*) AS plays, min(ts) AS first, max(ts) AS last,
                   count(*) FILTER (WHERE ts >= make_date(%(year)s, 1, 1)
                                    AND ts < make_date(%(year)s + 1, 1, 1)) AS this_year
              FROM spotify_plays""", {"year": year})
        sp = cur.fetchone()
        if sp and sp["plays"]:
            a["spotify"] = {"plays_all_time": sp["plays"], "this_year": sp["this_year"],
                            "first": sp["first"].isoformat() if sp["first"] else None,
                            "last": sp["last"].isoformat() if sp["last"] else None}

        # Podcasts: episodes touched this year (last_played_at, Pacific).
        try:
            cur.execute(f"""
                SELECT f.id AS feed_id, f.title AS feed, count(*) AS episodes,
                       count(*) FILTER (WHERE e.is_completed = 1) AS finished,
                       round(sum(CASE WHEN e.is_completed = 1 THEN COALESCE(e.audio_duration, e.played_position)
                                      ELSE e.played_position END) / 60.0)::int AS minutes
                  FROM rss_episodes e JOIN rss_feeds f ON f.id = e.feed_id
                 WHERE (e.played_position > 0 OR e.is_completed = 1)
                   AND ((e.last_played_at IS NOT NULL
                         AND (e.last_played_at AT TIME ZONE 'UTC') AT TIME ZONE '{TZ}' >= make_date(%(year)s, 1, 1)
                         AND (e.last_played_at AT TIME ZONE 'UTC') AT TIME ZONE '{TZ}' < make_date(%(year)s + 1, 1, 1))
                        -- last_played_at only exists since May 2026 and was never
                        -- backfilled: undated listening (simpson1045 finished Talk Ville
                        -- season 1, 28 episodes) belongs to NASRadio's first year.
                        OR (e.last_played_at IS NULL AND %(year)s = 2026))
                 GROUP BY f.id, f.title ORDER BY minutes DESC NULLS LAST""", {"year": year})
            feeds = cur.fetchall()
            if feeds:
                a["podcasts"] = {
                    "minutes": sum(r["minutes"] or 0 for r in feeds),
                    "episodes": sum(r["episodes"] for r in feeds),
                    "finished": sum(r["finished"] for r in feeds),
                    "top": [{"feed_id": r["feed_id"], "title": r["feed"], "episodes": r["episodes"],
                             "minutes": r["minutes"] or 0} for r in feeds[:3]],
                }
        except Exception:
            conn.rollback()

        # TV casts the server ran before it recorded plays (until Dec 3,
        # 2026): only their length is known, from the logs (Sep 7 on).
        # Filled by backfill_tv_estimate.py; songs unknown, so it adds to
        # time only, never to the top lists.
        try:
            cur.execute("""
                SELECT month, label, minutes FROM wrapped_tv_estimate
                 WHERE year = %(year)s""", {"year": year})
            est = cur.fetchall()
        except Exception:
            conn.rollback()
            est = []
        if est:
            by_label = {}
            for r in est:
                by_label[r["label"]] = by_label.get(r["label"], 0) + r["minutes"]
                a["months"][r["month"] - 1]["tv_minutes"] = (
                    a["months"][r["month"] - 1].get("tv_minutes", 0) + r["minutes"])
            a["tv_estimate"] = {
                "minutes": sum(r["minutes"] for r in est),
                "since": "2026-09-07",
                "top": [{"label": k, "minutes": v} for k, v in
                        sorted(by_label.items(), key=lambda kv: -kv[1])[:5]],
            }

        try:
            cur.execute(f"""
                SELECT s.id AS song_id, s.title, a.author, p.position_seconds, p.finished,
                       COALESCE(s.duration, 0) AS duration
                  FROM audiobook_progress p
                  JOIN songs s ON s.id = p.song_id
                  LEFT JOIN audiobooks a ON a.song_id = s.id
                 WHERE p.user_id = %(uid)s
                   AND (p.updated_at AT TIME ZONE 'UTC') AT TIME ZONE '{TZ}'
                       >= make_date(%(year)s, 1, 1)
                 ORDER BY p.updated_at DESC""", {"uid": g.user["id"], "year": year})
            books = cur.fetchall()
            a["audiobooks"] = [{
                "song_id": b["song_id"], "title": b["title"], "author": b["author"],
                "finished": bool(b["finished"]),
                "minutes": int((b["duration"] if b["finished"] else b["position_seconds"]) / 60),
            } for b in books]
        except Exception:
            conn.rollback()
            a["audiobooks"] = []

        _pick_songs(a)
        if a.get("top_artists"):
            ta = a["top_artists"][0]
            tt = _rows(cur, """
                SELECT title, count(*) AS plays FROM y WHERE artist_id = %(aid)s
                 GROUP BY song_id, title ORDER BY plays DESC LIMIT 1""",
                       {"year": year, "aid": ta["artist_id"]})
            if tt:
                ta["top_track"] = {"title": tt[0]["title"], "plays": tt[0]["plays"]}
        return jsonify(a)
    finally:
        conn.close()


def _pick_songs(a):
    """One song per card, never the same one twice (Dec 3, 2026: "Ball Pit"
    was the top song, mcbaise's top song AND the top 2020s song, so it played
    on five cards). Walks the cards in the app's order; each list offers its
    6 most-played songs and the first not yet used wins. The top song itself
    still opens and closes the deck, and on repeat keeps its own song."""
    songs = a.get("top_songs") or []
    used = {s["song_id"] for s in songs[:3]}
    if a.get("on_repeat"):
        used.add(a["on_repeat"]["song_id"])

    def pick(item):
        if not item:
            return
        ids = item.pop("top_song_ids", None) or []
        choice = next((i for i in ids if i not in used), ids[0] if ids else None)
        item["top_song_id"] = choice
        if choice:
            used.add(choice)

    for key in ("top_artists", "top_albums"):
        lst = a.get(key) or []
        for i, item in enumerate(lst):
            if i == 0:
                pick(item)
            else:
                ids = item.pop("top_song_ids", None) or []
                item["top_song_id"] = ids[0] if ids else None
    months = a.get("months") or []
    if months:
        busiest = max(range(len(months)),
                      key=lambda k: (months[k].get("minutes") or 0) + (months[k].get("tv_minutes") or 0))
        for k, m in enumerate(months):
            if k == busiest:
                pick(m)
            else:
                ids = m.pop("top_song_ids", None) or []
                m["top_song_id"] = ids[0] if ids else None
    for key in ("decades",):
        for i, item in enumerate(a.get(key) or []):
            if i == 0:
                pick(item)
            else:
                ids = item.pop("top_song_ids", None) or []
                item["top_song_id"] = ids[0] if ids else None
    for i, item in enumerate((a.get("new_artists") or {}).get("top") or []):
        if i == 0:
            pick(item)
        else:
            ids = item.pop("top_song_ids", None) or []
            item["top_song_id"] = ids[0] if ids else None
