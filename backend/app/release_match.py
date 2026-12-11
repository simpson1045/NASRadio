"""Which MusicBrainz release is this folder? (Import screen "★ Best match")

A release group (e.g. Christopher Cross, 1979) holds every pressing: CDs,
SHM-CDs, vinyl, 8-tracks, standard and hi-res downloads, expanded editions.
The folder being imported carries enough clues to pick one, the same ones a
person would check by hand (Oct 27: the 24/96 "WEBQ" Christopher Cross =
the 2015 hi-res digital release):

  - track count                   -> rules out expanded/deluxe editions
  - bit depth / sample rate       -> 24-bit or >48 kHz can't be a CD
  - track lengths vs MB lengths   -> different masters differ by seconds
  - the .nfo "Source:" / label    -> WEB vs CD vs vinyl, Rhino/Warner...
  - folder-name hints             -> [Flac 24-96], Vinyl, WEB, SACD

score_releases() adds {"match": {"score", "reasons": [{"ok", "text"}]}} to
each release and returns which one (if any) is the clear best match.
"""

import os
import re

from mutagen import File as MutagenFile

AUDIO_EXTENSIONS = {".flac", ".mp3", ".m4a", ".wav", ".ogg", ".opus",
                    ".aac", ".wma", ".wv", ".ape", ".aiff", ".dsf", ".dff"}

# Points needed to call a release the best match, and the lead it needs
# over the runner-up; closer than that and the app says "possible match".
_MIN_SCORE = 40
_CLEAR_LEAD = 10


def cue_image_names(folder):
    """Lower-cased names of whole-album images that a .cue in `folder` (or
    below) describes with a single FILE line, the rule the import uses to
    skip them. Dec 3, 2026: Bad Company - Straight Shooter (WPCR-13903) had
    the 8 split tracks AND the original image + .cue, and was matched as a
    9-track, 1:17:25 album that fit no release."""
    names = set()
    for root, dirs, fnames in os.walk(folder):
        for fn in fnames:
            if not fn.lower().endswith(".cue"):
                continue
            try:
                with open(os.path.join(root, fn), "r", encoding="utf-8", errors="ignore") as f:
                    refs = re.findall(r'^\s*FILE\s+"([^"]+)"', f.read(), re.IGNORECASE | re.MULTILINE)
            except OSError:
                continue
            if len(refs) == 1:
                names.add(os.path.basename(refs[0].replace("\\", "/")).lower())
    return names


def analyze_folder(folder, scans=True):
    """Folder -> facts used for matching (no MusicBrainz involved)."""
    files = sorted(
        os.path.join(folder, f) for f in os.listdir(folder)
        if os.path.splitext(f)[1].lower() in AUDIO_EXTENSIONS)
    # The original image beside its split tracks isn't one of the tracks.
    images = cue_image_names(folder)
    tracks = [p for p in files if os.path.basename(p).lower() not in images]
    if images and len(tracks) > len(images):
        files = tracks
    lengths, bits, rates = [], set(), set()
    samples = []  # exact sample counts, for the disc's table of contents
    for path in files:
        try:
            m = MutagenFile(path)
        except Exception:
            m = None
        info = getattr(m, "info", None) if m is not None else None
        if info is None:
            continue
        samples.append(getattr(info, "total_samples", None))
        if getattr(info, "length", None):
            lengths.append(int(round(info.length * 1000)))
        b = getattr(info, "bits_per_sample", None)
        if b:
            bits.add(int(b))
        r = getattr(info, "sample_rate", None)
        if r:
            rates.add(int(r))

    nfo_source = nfo_label = None
    for f in os.listdir(folder):
        if f.lower().endswith(".nfo"):
            try:
                with open(os.path.join(folder, f), encoding="utf-8",
                          errors="replace") as fh:
                    text = fh.read(20000)
            except OSError:
                continue
            m = re.search(r"^\s*Source\W*:\s*(.+?)\s*$", text, re.M | re.I)
            if m:
                nfo_source = m.group(1).strip()
            m = re.search(r"^\s*(?:Label|Information|Publisher)\W*:\s*(.+?)\s*$",
                          text, re.M | re.I)
            if m:
                nfo_label = m.group(1).strip()
            break

    name = os.path.basename(folder.rstrip("/")).lower()
    hint = None
    if (re.search(r"\bmini[ -]?lp\b|paper ?sleeve|kamijacket|\b(shm|blu-?spec|uhq|hq)-?cd\b", name)
            or (re.search(r"\bcd\b", name) and re.search(r"\blp\b", name))):
        # Japanese mini-LP / paper-sleeve CDs: a CD in a replica LP sleeve
        # ("Warner Music Japan Mini LP CD 2010" was read as vinyl).
        hint = "cd"
    elif re.search(r"\b(vinyl|lp|needle ?drop|vinylrip)\b", name):
        hint = "vinyl"
    elif re.search(r"\b(web|webrip|web-?dl|itunes|qobuz|tidal|hdtracks)\b", name):
        hint = "digital"
    elif re.search(r"\bsacd\b", name):
        hint = "sacd"
    elif re.search(r"\bcd(rip)?\b", name):
        hint = "cd"

    # Catalog numbers, years and countries named in the folder name and its
    # small text files (info.txt, .nfo, .log, .cue): they tell identical CD
    # pressings apart (Dec 3, 2026: nine 8-track Straight Shooter CDs tied).
    texts = [os.path.basename(folder.rstrip("/"))]
    for f in os.listdir(folder):
        if os.path.splitext(f)[1].lower() in (".txt", ".nfo", ".log", ".cue"):
            try:
                with open(os.path.join(folder, f), encoding="utf-8", errors="replace") as fh:
                    texts.append(fh.read(20000))
            except OSError:
                pass
    blob = "\n".join(texts)
    catalogs, barcodes, mb_ids = set(), set(), set()
    _codes_from_text(blob, catalogs, barcodes)
    # Tags: a Picard-tagged rip names its exact release; many rips carry
    # BARCODE / CATALOGNUMBER tags.
    if files:
        _codes_from_tags(files[0], catalogs, barcodes, mb_ids)
    # Scans: the barcode and the catalog number printed on the back cover /
    # tray / OBI (Dec 3, 2026: Bee Gees Number Ones = 2011 GB Reprise
    # 8122-79885-7, barcode 081227988579, only on Artwork/Back.PNG).
    # scans=False (the "In this download" line): skip the ~20 s OCR.
    scan_cats, scan_bars = _codes_from_scans(folder) if scans else (set(), set())
    catalogs |= scan_cats
    barcodes |= scan_bars
    catalogs.discard("")
    years = {int(y) for y in re.findall(r"\b(19[5-9]\d|20[0-4]\d)\b", texts[0])}
    countries = {code for word, code in _COUNTRY_WORDS if re.search(word, name)}

    # The disc's table of contents (CD sectors = 588 samples at 44.1 kHz),
    # for MusicBrainz's disc lookup: it tells different masters / track
    # layouts apart even when the track lengths round the same.
    toc = None
    if (samples and all(isinstance(s, int) and s > 0 and s % 588 == 0 for s in samples)
            and rates == {44100}):
        offsets, pos = [], 150
        for s in samples:
            offsets.append(pos)
            pos += s // 588
        toc = [1, len(samples), pos] + offsets

    max_bits = max(bits) if bits else None
    max_rate = max(rates) if rates else None
    return {
        "catalogs": sorted(catalogs),
        "barcodes": sorted(barcodes),
        "scan_barcodes": sorted(scan_bars),
        "mb_release_ids": sorted(mb_ids),
        "toc": toc,
        "years": sorted(years),
        "countries": sorted(countries),
        "track_count": len(files),
        "lengths": lengths if len(lengths) == len(files) else [],
        "bits": max_bits,
        "rate": max_rate,
        "hires": bool((max_bits and max_bits > 16) or (max_rate and max_rate > 48000)),
        "nfo_source": nfo_source,
        "nfo_label": nfo_label,
        "name_hint": hint,
    }


_COUNTRY_WORDS = [(r"\bjapan(ese)?\b|\bjpn?\b", "JP"), (r"\b(uk|england|britain)\b", "GB"),
                  (r"\b(usa|us)\b", "US"), (r"\bgermany|\bgerman\b", "DE"),
                  (r"\beurope(an)?\b|\beu\b", "XE"), (r"\bfrance\b", "FR"),
                  (r"\bcanada\b", "CA"), (r"\baustralia\b", "AU"), (r"\bkorea\b", "KR")]


def _norm_cat(s):
    return re.sub(r"[^A-Z0-9]", "", (s or "").upper())


def _norm_bar(s):
    """Barcode digits without leading zeros: UPC-A 081227988579 and EAN-13
    0081227988579 are the same code."""
    return re.sub(r"\D", "", s or "").lstrip("0")


def _codes_from_text(text, catalogs, barcodes):
    """Catalog numbers and barcodes in free text (folder name, .nfo/.log/
    .cue/.txt, OCR of a scan)."""
    for a, b in re.findall(r"\b([A-Z]{2,6})[- ]?(\d{3,6})\b", text):
        catalogs.add(_norm_cat(a + b))                       # WPCR-13903
    for c in re.findall(r"(?<![\d-])(\d{3,5}[- ]\d{3,6}(?:[- ]\d{1,3})?)(?![\d-])", text):
        catalogs.add(_norm_cat(c))                           # 8122-79885-7
    for b in re.findall(r"(?<![\d-])(\d{12,14})(?![\d-])", text):
        barcodes.add(_norm_bar(b))                           # 081227988579, cue CATALOG
    for parts in re.findall(r"(?<![\d])(\d)\s(\d{5})\s(\d{5})\s(\d)(?![\d])", text):
        barcodes.add(_norm_bar("".join(parts)))              # 0 81227 98857 9 as printed


def _tag_values(v):
    out = []
    for x in (v if isinstance(v, list) else [v]):
        x = getattr(x, "text", x)          # ID3 frames
        for y in (x if isinstance(x, list) else [x]):
            if isinstance(y, bytes):       # MP4 freeform
                y = y.decode("utf-8", "ignore")
            out.append(str(y).strip())
    return out


def _codes_from_tags(path, catalogs, barcodes, mb_ids):
    try:
        tags = MutagenFile(path).tags
    except Exception:
        return
    if not tags:
        return
    for k in list(tags.keys()):
        kl = str(k).lower().replace("_", " ")
        try:
            vals = _tag_values(tags[k])
        except Exception:
            continue
        if ("musicbrainz" in kl and "album" in kl and "id" in kl
                and "artist" not in kl and "group" not in kl):
            mb_ids.update(v for v in vals if re.fullmatch(r"[0-9a-f-]{36}", v))
        elif any(w in kl for w in ("barcode", "upc", "ean")):
            barcodes.update(_norm_bar(v) for v in vals if len(re.sub(r"\D", "", v)) >= 8)
        elif any(w in kl for w in ("catalog", "labelno", "label no")):
            catalogs.update(_norm_cat(v) for v in vals)


_TOC_CACHE = {}


def toc_release_ids(toc):
    """MusicBrainz releases whose CD has exactly this table of contents
    (fuzzy discid lookup). [] when unknown or the lookup fails, which turns
    the TOC signal off rather than penalizing everything."""
    if not toc:
        return []
    key = " ".join(str(x) for x in toc)
    if key in _TOC_CACHE:
        return _TOC_CACHE[key]
    status = 0
    try:
        from app.genre_fetcher import _mb_get
        status, data = _mb_get("discid/-", {"toc": key, "cdstubs": "no"}, retries=4)
        ids = [r.get("id") for r in (data or {}).get("releases") or [] if r.get("id")] \
            if status == 200 else []
    except Exception:
        ids = []
    if ids or status == 404:
        _TOC_CACHE[key] = ids
    return ids


_SCAN_CACHE = {}
_SCAN_LOCKS = {}
_SCAN_IMAGE = re.compile(r"\.(png|jpe?g|tiff?|bmp|webp)$", re.I)


def _codes_from_scans(folder):
    """Barcodes (zbarimg) and printed catalog numbers (tesseract) off the
    back / inlay / tray / OBI / disc / matrix scans. Up to 4 images, cached
    per folder; nothing if the tools aren't installed."""
    import shutil

    zbar, tess = shutil.which("zbarimg"), shutil.which("tesseract")
    if not (zbar or tess):
        return set(), set()
    pics = []
    for root, dirs, fnames in os.walk(folder):
        for fn in fnames:
            if not _SCAN_IMAGE.search(fn):
                continue
            n = fn.lower()
            if re.search(r"back|rear|tray|inlay|traseira|r[uü]ck", n):
                pics.append((0, os.path.join(root, fn)))
            elif re.search(r"obi|matrix|disc|\bcd\b", n):
                pics.append((1, os.path.join(root, fn)))
    backs = {p for k, p in pics if k == 0}
    pics = [p for _, p in sorted(pics)][:4]
    if not pics:
        return set(), set()
    try:
        key = tuple((p, os.path.getmtime(p)) for p in pics)
    except OSError:
        key = tuple(pics)
    # One read per folder: the release list arriving while folder-facts'
    # background read is still running waits for it instead of running
    # tesseract a second time (Dec 3, 2026: 32 s of the app's 45 s timeout).
    import threading
    with _SCAN_LOCKS.setdefault(key, threading.Lock()):
        if key not in _SCAN_CACHE:
            _SCAN_CACHE[key] = _read_scans(pics, backs, zbar, tess)
    return _SCAN_CACHE[key]


def _read_scans(pics, backs, zbar, tess):
    import subprocess

    cats, bars = set(), set()
    for p in pics:
        if zbar:
            try:
                out = subprocess.run([zbar, "--raw", "-q", p], capture_output=True,
                                     text=True, timeout=45).stdout
                for line in out.split():
                    d = re.sub(r"\D", "", line)
                    if 8 <= len(d) <= 14:
                        bars.add(_norm_bar(d))
            except Exception:
                pass
        if tess and "matrix" not in os.path.basename(p).lower():
            # psm 3 (whole page) read Bee Gees' tiny "8122-79885-7"; sparse
            # psm 11 missed it. Back covers get a second, sparse pass (12).
            for psm in (("3", "12") if p in backs else ("3",)):
                try:
                    out = subprocess.run([tess, p, "-", "--psm", psm], capture_output=True,
                                         text=True, timeout=90).stdout
                    _codes_from_text(out, cats, bars)
                except Exception:
                    pass
    return cats, bars


def _kind(formats):
    f = " ".join(formats).lower()
    if "digital" in f:
        return "digital"
    if "sacd" in f:
        return "sacd"
    if "vinyl" in f or '"' in f:
        return "vinyl"
    if "cd" in f:
        return "cd"
    return "other"


def _source_kind(source):
    s = (source or "").lower()
    if not s:
        return None
    if "web" in s or "itunes" in s or "qobuz" in s or "tidal" in s or "flac" == s:
        return "digital"
    if "vinyl" in s or "lp" in s.split():
        return "vinyl"
    if "sacd" in s:
        return "sacd"
    if "cd" in s:
        return "cd"
    return None


def _fmt_quality(facts):
    if facts["bits"] and facts["rate"]:
        return f"{facts['bits']}-bit/{facts['rate'] / 1000:g} kHz"
    return "hi-res" if facts["hires"] else "standard resolution"


def score_releases(releases, facts):
    """Annotate releases in place; return {"best", "candidates", "summary"}."""
    src = _source_kind(facts.get("nfo_source"))
    label_words = {w for w in re.findall(r"[a-z0-9]{3,}", (facts.get("nfo_label") or "").lower())
                   if w not in {"records", "music", "entertainment", "the", "inc", "ltd"}}

    for r in releases:
        score, reasons = 0, []

        def add(points, ok, text):
            nonlocal score
            score += points
            reasons.append({"ok": ok, "text": text})

        kind = _kind(r.get("formats") or [])
        n, mine = r.get("track_count") or 0, facts["track_count"]
        if n and mine:
            if n == mine:
                add(30, True, f"{mine} tracks")
            else:
                add(-40, False, f"has {n} tracks, yours has {mine}")

        lengths = r.get("track_lengths") or []
        if facts["lengths"] and len(lengths) == len(facts["lengths"]) and all(lengths):
            diff = sum(abs(a - b) for a, b in zip(facts["lengths"], lengths)) / len(lengths) / 1000
            if diff <= 2:
                add(30, True, f"track lengths match (±{diff:.0f}s)")
            elif diff <= 5:
                add(15, True, f"track lengths close (±{diff:.0f}s)")
            else:
                add(-10, False, f"track lengths differ by ~{diff:.0f}s")

        q = _fmt_quality(facts)
        dis = (r.get("disambiguation") or "").lower()
        if facts["hires"]:
            if kind in ("cd",):
                add(-30, False, f"{q} can't come from a CD")
            elif kind == "digital":
                if re.search(r"hi-?res|24[- ]?bit|96|192", dis):
                    add(30, True, f"{q} → hi-res download (MusicBrainz marks it hi-res)")
                else:
                    add(5, True, f"a {q} download, but this one isn't marked hi-res")
            elif kind == "vinyl":
                add(5, True, f"{q} could be a vinyl rip")
            elif kind == "sacd":
                add(5, True, f"{q} could be an SACD rip")
        elif facts["bits"]:
            if kind in ("cd", "digital"):
                add(5, True, f"{q} fits a {'CD' if kind == 'cd' else 'download'}")

        if src:
            if src == kind:
                add(15, True, f".nfo says {facts['nfo_source']}")
            elif kind in ("digital", "cd", "vinyl", "sacd"):
                add(-20, False, f".nfo says {facts['nfo_source']}, this is {kind}")
        elif facts.get("name_hint"):
            if facts["name_hint"] == kind:
                add(10, True, f"folder name says {facts['name_hint']}")

        labels = " ".join(r.get("labels") or []).lower()
        if label_words and labels and any(w in labels for w in label_words):
            add(5, True, f"label matches ({', '.join(r.get('labels')[:2])})")

        if r.get("id") in (facts.get("mb_release_ids") or []):
            add(100, True, "your files' tags name this exact release")
        bc = _norm_bar(r.get("barcode"))
        if bc and bc in (facts.get("barcodes") or []):
            where = " (read off the cover scan)" if bc in (facts.get("scan_barcodes") or []) else ""
            add(45, True, f"barcode {r.get('barcode')} matches{where}")
        toc_ids = facts.get("toc_release_ids")
        if toc_ids:
            if r.get("id") in toc_ids:
                add(15, True, "same disc as yours (table of contents)")
            else:
                add(-15, False, "a different disc (table of contents)")

        cats = {_norm_cat(c): c for c in (r.get("catalog_numbers") or []) if _norm_cat(c)}
        hit = next((orig for n, orig in cats.items() if n in (facts.get("catalogs") or [])), None)
        if hit:
            add(40, True, f"catalog number {hit} matches")
        year = (r.get("date") or "")[:4]
        if year.isdigit() and int(year) in (facts.get("years") or []):
            add(6, True, f"folder name says {year}")
        if r.get("country") and r["country"] in (facts.get("countries") or []):
            add(6, True, f"folder name says {r['country']}")

        r["match"] = {"score": score, "reasons": reasons}

    ranked = sorted(releases, key=lambda x: x["match"]["score"], reverse=True)
    best, candidates = None, []
    if ranked and ranked[0]["match"]["score"] >= _MIN_SCORE:
        top = ranked[0]["match"]["score"]
        candidates = [x["id"] for x in ranked if top - x["match"]["score"] < _CLEAR_LEAD]
        if len(candidates) == 1:
            best = candidates[0]
    for x in releases:
        x["match"]["best"] = x["id"] == best
        x["match"]["candidate"] = best is None and x["id"] in candidates

    bits = [f"{facts['track_count']} tracks", _fmt_quality(facts)]
    if facts.get("nfo_source"):
        bits.append(f".nfo: {facts['nfo_source']}")
    return {"best": best, "candidates": candidates, "summary": " · ".join(bits)}
