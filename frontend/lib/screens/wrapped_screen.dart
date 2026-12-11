// NASRadio Wrapped: the year in listening as a deck of full-screen cards
// (Dec 3, 2026). Everything is computed by GET /api/wrapped/<year>
// (backend/app/wrapped.py); this screen only lays it out. Tap the right side
// (or →/space) for the next card, the left side (or ←) to go back.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:audioplayers/audioplayers.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../main.dart' show globalAudioPlayerService;
import '../services/api_service.dart';

const _cyan = Color(0xFF00d4ff);
const _purple = Color(0xFFa855f7);
const _amber = Color(0xFFFFB74D);
const _teal = Color(0xFF4db6ac);
const _pink = Color(0xFFff4d8d);

const _months = [
  'January', 'February', 'March', 'April', 'May', 'June', 'July',
  'August', 'September', 'October', 'November', 'December'
];

String _n(num v) {
  final s = v.round().toString();
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return b.toString();
}

String _hour12(int h) => '${h % 12 == 0 ? 12 : h % 12} ${h < 12 ? 'AM' : 'PM'}';

class WrappedScreen extends StatefulWidget {
  final int year;
  /// Already-fetched data (tests / previews); null = load from the server.
  final Map<String, dynamic>? preload;
  const WrappedScreen({super.key, required this.year, this.preload});

  /// December shows this year's; January still shows last year's.
  static int get seasonYear {
    final now = DateTime.now();
    return now.month == 1 ? now.year - 1 : now.year;
  }

  static bool get inSeason {
    final m = DateTime.now().month;
    return m == 12 || m == 1;
  }

  @override
  State<WrappedScreen> createState() => _WrappedScreenState();
}

class _WrappedScreenState extends State<WrappedScreen> with SingleTickerProviderStateMixin {
  final _api = ApiService();
  final _focus = FocusNode();
  Map<String, dynamic>? _d;
  String? _error;
  int _i = 0;
  // Music under the cards; whatever was playing pauses and comes back after.
  late final _ClipPlayer _clips = _ClipPlayer(_api);
  bool _resumeMain = false;
  final _cardKey = GlobalKey();
  // Chart bars grow from 0 each time a card opens.
  late final AnimationController _grow =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..forward();
  double get _g => Curves.easeOutCubic.transform(_grow.value);

  @override
  void initState() {
    super.initState();
    if (widget.preload == null && globalAudioPlayerService.isPlaying) {
      _resumeMain = true;
      globalAudioPlayerService.togglePlayPause();
    }
    _load();
  }

  @override
  void dispose() {
    _focus.dispose();
    _grow.dispose();
    _clips.dispose();
    if (_resumeMain) globalAudioPlayerService.togglePlayPause();
    super.dispose();
  }

  /// The song for each card (null = keep the current one going).
  int? _songOf(List<Map> list, [int i = 0, String key = 'top_song_id']) =>
      list.length > i ? (list[i][key] as num?)?.toInt() : null;

  void _playFor(_Card card) {
    if (widget.preload == null) _clips.play(card.song);
  }

  /// Saves the card on screen as a picture: the share sheet on phones,
  /// Downloads on desktop.
  Future<void> _share() async {
    try {
      final boundary = _cardKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 2.5);
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
      final name = 'NASRadio-Wrapped-${widget.year}-${_i + 1}.png';
      if (Platform.isAndroid || Platform.isIOS) {
        final f = File('${(await getTemporaryDirectory()).path}/$name');
        await f.writeAsBytes(bytes);
        await SharePlus.instance.share(ShareParams(
            files: [XFile(f.path)], text: 'My ${widget.year} on NASRadio'));
      } else {
        final dir = await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
        final f = File('${dir.path}${Platform.pathSeparator}$name');
        await f.writeAsBytes(bytes);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Saved ${f.path}')));
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Couldn't share: $e")));
      }
    }
  }

  Future<void> _load() async {
    if (widget.preload != null) {
      _d = widget.preload;
      return;
    }
    try {
      final d = await _api.getWrapped(widget.year);
      if (!mounted) return;
      setState(() => _d = d);
      _playFor(_cards().first);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  List<_Card> _cards() {
    final d = _d!;
    final t = (d['totals'] as Map?) ?? const {};
    List<Map> l(String k) => ((d[k] as List?) ?? const []).cast<Map>();
    final songs = l('top_songs');
    final topSong = _songOf(songs, 0, 'song_id');
    final out = <_Card>[_Card(_intro, topSong)];
    if ((t['plays'] ?? 0) == 0) return out..add(_Card(_empty, null));
    out.add(_Card(_minutes, null));
    if (d['tv_estimate'] != null) out.add(_Card(_onTheTv, null));
    if (l('top_artists').isNotEmpty) out.add(_Card(_topArtists, _songOf(l('top_artists'))));
    if (songs.isNotEmpty) out.add(_Card(_topSongs, topSong));
    if (l('top_albums').isNotEmpty) out.add(_Card(_topAlbums, _songOf(l('top_albums'))));
    final months = l('months');
    var busiest = 0;
    for (var k = 1; k < months.length; k++) {
      num m(int i) => (months[i]['minutes'] ?? 0) + (months[i]['tv_minutes'] ?? 0);
      if (m(k) > m(busiest)) busiest = k;
    }
    out.add(_Card(_monthsCard, _songOf(months, busiest)));
    if (d['biggest_day'] != null) {
      out.add(_Card(_biggestDay, ((d['on_repeat'] as Map?)?['song_id'] as num?)?.toInt() ??
          ((d['biggest_day'] as Map)['top_song_id'] as num?)?.toInt()));
    }
    out.add(_Card(_timeOfDay, _songOf(songs, 1, 'song_id')));
    if (l('decades').isNotEmpty) out.add(_Card(_sound, _songOf(l('decades'))));
    final na = ((d['new_artists'] as Map?)?['top'] as List?)?.cast<Map>() ?? const <Map>[];
    if (((d['new_artists'] as Map?)?['count'] ?? 0) > 0) out.add(_Card(_newToYou, _songOf(na)));
    if (d['spotify'] != null) out.add(_Card(_spotify, _songOf(songs, 2, 'song_id')));
    if (d['podcasts'] != null) out.add(_Card(_podcasts, null));
    if (l('audiobooks').isNotEmpty) out.add(_Card(_books, null));
    out.add(_Card(_outro, topSong));
    return out;
  }

  void _go(int delta, int count) {
    final next = _i + delta;
    if (next < 0) return;
    if (next >= count) {
      Navigator.of(context).pop();
      return;
    }
    setState(() => _i = next);
    _grow.forward(from: 0);
    _playFor(_cards()[next]);
  }

  @override
  Widget build(BuildContext context) {
    if (_d == null) {
      return Scaffold(
        backgroundColor: const Color(0xFF0a0e27),
        appBar: AppBar(backgroundColor: Colors.transparent, title: Text('${widget.year} Wrapped')),
        body: Center(
          child: _error == null
              ? const CircularProgressIndicator(color: _cyan)
              : Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text("Couldn't load your year: $_error",
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white70)),
                ),
        ),
      );
    }
    final cards = _cards();
    if (_i >= cards.length) _i = cards.length - 1;
    return Scaffold(
      backgroundColor: Colors.black,
      body: KeyboardListener(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: (e) {
          if (e is! KeyDownEvent) return;
          final k = e.logicalKey;
          // Arrows, space, Enter and a TV remote's D-pad (select = OK).
          if (k == LogicalKeyboardKey.arrowRight || k == LogicalKeyboardKey.arrowDown ||
              k == LogicalKeyboardKey.space || k == LogicalKeyboardKey.enter ||
              k == LogicalKeyboardKey.select || k == LogicalKeyboardKey.gameButtonA) {
            _go(1, cards.length);
          } else if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowUp) {
            _go(-1, cards.length);
          } else if (k == LogicalKeyboardKey.escape) {
            Navigator.of(context).pop();
          }
        },
        child: LayoutBuilder(
          builder: (context, c) => GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (tap) =>
                _go(tap.localPosition.dx < c.maxWidth / 3 ? -1 : 1, cards.length),
            child: Stack(children: [
              Positioned.fill(
                // The share capture: one boundary around the switcher, so the
                // key is never on two cards at once mid-transition.
                child: RepaintBoundary(
                  key: _cardKey,
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 350),
                    child: KeyedSubtree(
                      key: ValueKey(_i),
                      child: AnimatedBuilder(
                          animation: _grow, builder: (_, __) => cards[_i].build()),
                    ),
                  ),
                ),
              ),
              // Positioned: a plain child would size the Stack to this row
              // (the Scaffold body is loosely constrained) and squash the cards.
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 8, 4, 0),
                  child: Row(children: [
                    for (var k = 0; k < cards.length; k++)
                      Expanded(
                        child: Container(
                          height: 3,
                          margin: const EdgeInsets.symmetric(horizontal: 2),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: k <= _i ? 0.9 : 0.25),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    if (widget.preload == null)
                      IconButton(
                        tooltip: _clips.muted ? 'Music on' : 'Music off',
                        icon: Icon(_clips.muted ? Icons.volume_off : Icons.volume_up,
                            color: Colors.white),
                        onPressed: () => setState(_clips.toggleMute),
                      ),
                    IconButton(
                      tooltip: 'Share this card',
                      icon: const Icon(Icons.ios_share, color: Colors.white),
                      onPressed: _share,
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, color: Colors.white),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ]),
                ),
              ),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  // ── Building blocks ──────────────────────────────────────────────────

  Widget _slide(List<Color> colors, List<Widget> children, {String? backdrop}) => Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: colors,
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: Stack(children: [
          if (backdrop != null) Positioned.fill(child: _Backdrop(backdrop)),
          SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(28, 56, 28, 28),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  // Each line fades and slides in after the one before.
                  children: [
                    for (var k = 0; k < children.length; k++) _Reveal(index: k, child: children[k]),
                  ],
                ),
              ),
            ),
          ),
          ),
        ]),
      );

  Widget _kicker(String s, Color c) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Text(s.toUpperCase(),
            style: TextStyle(
                color: c, fontSize: 13, fontWeight: FontWeight.w800, letterSpacing: 2.2)),
      );

  Widget _big(String s, {double size = 46}) => Text(s,
      style: TextStyle(
          color: Colors.white, fontSize: size, fontWeight: FontWeight.w800, height: 1.05));

  Widget _body(String s) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Text(s,
            style: const TextStyle(color: Colors.white70, fontSize: 18, height: 1.35)),
      );

  Widget _art(String url, {double size = 56, bool round = false}) => ClipRRect(
        borderRadius: BorderRadius.circular(round ? size : 8),
        child: CachedNetworkImage(
          imageUrl: url,
          width: size,
          height: size,
          fit: BoxFit.cover,
          errorWidget: (_, __, ___) => Container(
            width: size,
            height: size,
            color: Colors.white10,
            child: Icon(round ? Icons.person : Icons.album, color: Colors.white38),
          ),
          placeholder: (_, __) => Container(width: size, height: size, color: Colors.white10),
        ),
      );

  Widget _row(int rank, Widget art, String title, String sub, String right) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(children: [
          SizedBox(
            width: 28,
            child: Text('$rank',
                style: const TextStyle(
                    color: Colors.white54, fontSize: 18, fontWeight: FontWeight.w800)),
          ),
          art,
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700)),
              if (sub.isNotEmpty)
                Text(sub,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white60, fontSize: 13)),
            ]),
          ),
          const SizedBox(width: 8),
          Text(right, style: const TextStyle(color: Colors.white70, fontSize: 13)),
        ]),
      );

  // ── Cards ────────────────────────────────────────────────────────────

  Widget _intro() => _slide(const [Color(0xFF0d1b2a), Color(0xFF1b1046)], [
        const Icon(Icons.graphic_eq, color: _cyan, size: 64),
        const SizedBox(height: 18),
        _kicker('NASRadio Wrapped', _cyan),
        _big('${widget.year}', size: 96),
        _body('Your year in music. Tap to begin.'),
      ]);

  Widget _empty() => _slide(const [Color(0xFF0d1b2a), Color(0xFF102a43)], [
        _kicker('Nothing yet', _cyan),
        _big('No plays in ${widget.year}'),
        _body('Play some music and come back.'),
      ]);

  int get _tvMinutes =>
      (((_d!['tv_estimate'] as Map?)?['minutes'] as num?) ?? 0).toInt();

  Widget _minutes() {
    final t = _d!['totals'] as Map;
    final minutes = (t['minutes'] as num).toInt() + _tvMinutes;
    return _slide(const [Color(0xFF003d5c), Color(0xFF0a1929)], [
      _kicker('You listened for', _cyan),
      _CountUp(value: minutes, size: 84),
      _big('minutes', size: 40),
      _body('That\'s about ${_n(minutes / 60)} hours: ${_n(t['plays'])} plays of '
          '${_n(t['songs'])} songs by ${_n(t['artists'])} artists.'),
      if (_tvMinutes > 0)
        _body('About ${_n(_tvMinutes / 60)} of those hours were TV casts, '
            'estimated from when they started and stopped.'),
    ]);
  }

  /// TV casts from before the server recorded their plays (Dec 3, 2026).
  Widget _onTheTv() {
    final tv = _d!['tv_estimate'] as Map;
    final top = ((tv['top'] as List?) ?? const []).cast<Map>();
    return _slide(const [Color(0xFF1a1a4d), Color(0xFF0a0e27)], [
      _kicker('On the TV', _cyan),
      _big('~${_n(_tvMinutes / 60)} hours', size: 56),
      _body('of music cast to your TV. '
          "The songs weren't tracked yet, but the time was."),
      const SizedBox(height: 18),
      for (var k = 0; k < top.length; k++)
        _row(k + 1, const Icon(Icons.tv, color: _cyan, size: 28),
            '${top[k]['label']}', '', '~${_n((top[k]['minutes'] as num) / 60)} h'),
    ]);
  }

  Widget _topArtists() {
    final list = (_d!['top_artists'] as List).cast<Map>();
    final top = list.first;
    return _slide(const [Color(0xFF3b0a5c), Color(0xFF0a0e27)], [
      _kicker('Your top artist', _purple),
      Center(child: _art(_api.getArtistImageUrl(top['artist_id']), size: 170, round: true)),
      const SizedBox(height: 18),
      _big('${top['name']}', size: 40),
      _body('${_n(top['plays'])} plays · about ${_n((top['minutes'] ?? 0) / 60)} hours · '
          '${top['songs']} different songs'),
      // The top artist's plays are often spread thin (Van Halen: 910 plays
      // over 237 songs), so its best song isn't in the top songs list.
      if (top['top_track'] is Map)
        _body('Your most-played ${top['name']} song: '
            '"${(top['top_track'] as Map)['title']}", ${(top['top_track'] as Map)['plays']} plays.'),
      const SizedBox(height: 18),
      for (var k = 1; k < list.length; k++)
        _row(k + 1, _art(_api.getArtistImageUrl(list[k]['artist_id']), size: 44, round: true),
            '${list[k]['name']}', '', '${_n(list[k]['plays'])} plays'),
    ], backdrop: _api.getArtistImageUrl(top['artist_id']));
  }

  Widget _topSongs() {
    final list = (_d!['top_songs'] as List).cast<Map>();
    return _slide(const [Color(0xFF5c1a0a), Color(0xFF0a0e27)], [
      _kicker('Your top songs', _amber),
      _big('"${list.first['title']}"', size: 36),
      _body('${list.first['artist']}, ${list.first['plays']} plays'),
      const SizedBox(height: 18),
      for (var k = 0; k < list.length; k++)
        _row(k + 1, _art(_api.getArtworkThumbUrl(list[k]['album_id'])),
            '${list[k]['title']}', '${list[k]['artist']}', '${list[k]['plays']}×'),
    ]);
  }

  Widget _topAlbums() {
    final list = (_d!['top_albums'] as List).cast<Map>();
    final top = list.first;
    return _slide(const [Color(0xFF0a4d4a), Color(0xFF0a0e27)], [
      _kicker('Your top albums', _teal),
      Center(child: _art(_api.getArtworkThumbUrl(top['album_id']), size: 190)),
      const SizedBox(height: 16),
      _big('${top['title']}', size: 30),
      _body('${top['artist']}${top['year'] != null ? ' · ${top['year']}' : ''} · '
          '${_n(top['plays'])} plays'),
      const SizedBox(height: 14),
      for (var k = 1; k < list.length; k++)
        _row(k + 1, _art(_api.getArtworkThumbUrl(list[k]['album_id']), size: 44),
            '${list[k]['title']}', '${list[k]['artist']}', '${_n(list[k]['plays'])}'),
    ]);
  }

  Widget _monthsCard() {
    final months = (_d!['months'] as List).cast<Map>();
    int tracked(int k) => ((months[k]['minutes'] as num?) ?? 0).toInt();
    int tv(int k) => ((months[k]['tv_minutes'] as num?) ?? 0).toInt();
    var busiest = 0;
    for (var k = 1; k < 12; k++) {
      if (tracked(k) + tv(k) > tracked(busiest) + tv(busiest)) busiest = k;
    }
    final maxMin = tracked(busiest) + tv(busiest);
    double h(int v) => maxMin == 0 ? 0 : 160 * v / maxMin;
    final anyTv = List.generate(12, tv).any((v) => v > 0);
    return _slide(const [Color(0xFF0d1b2a), Color(0xFF14314f)], [
      _kicker('Month by month', _cyan),
      _big(_months[busiest], size: 44),
      _body('was your biggest month: about ${_n(maxMin / 60)} hours.'),
      const SizedBox(height: 26),
      SizedBox(
        height: 190,
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          for (var k = 0; k < 12; k++)
            Expanded(
              child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                // TV casts (estimated) stacked on top of tracked listening.
                if (tv(k) > 0)
                  Container(
                    height: _g * h(tv(k)),
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    decoration: BoxDecoration(
                      color: _purple.withValues(alpha: 0.6),
                      borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
                    ),
                  ),
                Container(
                  height: 3 + _g * h(tracked(k)),
                  margin: const EdgeInsets.symmetric(horizontal: 3),
                  decoration: BoxDecoration(
                    color: k == busiest ? _cyan : _cyan.withValues(alpha: 0.35),
                    borderRadius: tv(k) > 0
                        ? const BorderRadius.vertical(bottom: Radius.circular(4))
                        : BorderRadius.circular(4),
                  ),
                ),
                const SizedBox(height: 6),
                Text(_months[k][0],
                    style: const TextStyle(color: Colors.white60, fontSize: 12)),
              ]),
            ),
        ]),
      ),
      if (anyTv) ...[
        const SizedBox(height: 14),
        Row(children: [
          Container(width: 12, height: 12, color: _purple.withValues(alpha: 0.6)),
          const SizedBox(width: 8),
          const Text('TV casts (estimated)',
              style: TextStyle(color: Colors.white60, fontSize: 13)),
        ]),
      ],
    ]);
  }

  Widget _biggestDay() {
    final b = _d!['biggest_day'] as Map;
    final date = DateTime.parse(b['date']);
    final rep = _d!['on_repeat'] as Map?;
    return _slide(const [Color(0xFF5c0a3b), Color(0xFF0a0e27)], [
      _kicker('Your biggest day', _pink),
      _big('${_months[date.month - 1]} ${date.day}', size: 52),
      _body('${b['plays']} plays${b['top_artist'] != null ? ', mostly ${b['top_artist']}' : ''}.'),
      if (rep != null) ...[
        const SizedBox(height: 34),
        _kicker('On repeat', _pink),
        Row(children: [
          _art(_api.getArtworkThumbUrl(rep['album_id']), size: 64),
          const SizedBox(width: 14),
          Expanded(
            child: Text(
              '"${rep['title']}" by ${rep['artist']}, ${rep['plays']} times on '
              '${_months[DateTime.parse(rep['date']).month - 1]} '
              '${DateTime.parse(rep['date']).day}.',
              style: const TextStyle(color: Colors.white, fontSize: 18, height: 1.3),
            ),
          ),
        ]),
      ],
    ]);
  }

  Widget _timeOfDay() {
    final hours = (_d!['hours'] as List).map((e) => (e as num).toInt()).toList();
    var peak = 0;
    for (var h = 1; h < 24; h++) {
      if (hours[h] > hours[peak]) peak = h;
    }
    final maxV = hours[peak] == 0 ? 1 : hours[peak];
    final label = peak >= 4 && peak < 9
        ? 'Early riser'
        : peak >= 9 && peak < 12
            ? 'Morning listener'
            : peak >= 12 && peak < 17
                ? 'Afternoon listener'
                : peak >= 17 && peak < 22
                    ? 'Evening listener'
                    : 'Night owl';
    return _slide(const [Color(0xFF3d2a00), Color(0xFF0a0e27)], [
      _kicker('When you listen', _amber),
      _big(label, size: 46),
      _body('Your music peaked around ${_hour12(peak)}.'),
      const SizedBox(height: 26),
      SizedBox(
        height: 120,
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          for (var h = 0; h < 24; h++)
            Expanded(
              child: Container(
                height: 3 + _g * 110 * hours[h] / maxV,
                margin: const EdgeInsets.symmetric(horizontal: 1.5),
                decoration: BoxDecoration(
                  color: h == peak ? _amber : _amber.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
        ]),
      ),
      const SizedBox(height: 6),
      const Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        Text('12 AM', style: TextStyle(color: Colors.white54, fontSize: 12)),
        Text('Noon', style: TextStyle(color: Colors.white54, fontSize: 12)),
        Text('11 PM', style: TextStyle(color: Colors.white54, fontSize: 12)),
      ]),
    ]);
  }

  Widget _sound() {
    final decades = (_d!['decades'] as List).cast<Map>();
    final genres = ((_d!['genres'] as List?) ?? const []).cast<Map>();
    final total = (_d!['totals'] as Map)['plays'] as num;
    final top = decades.first;
    final pct = total > 0 ? (100 * (top['plays'] as num) / total).round() : 0;
    String title(String g) =>
        g.split(' ').map((w) => w.isEmpty ? w : w[0].toUpperCase() + w.substring(1)).join(' ');
    return _slide(const [Color(0xFF1a3d0a), Color(0xFF0a0e27)], [
      _kicker('Your sound', const Color(0xFF9be15d)),
      _big('The ${top['decade']}s', size: 56),
      _body('$pct% of everything you played came from the ${top['decade']}s. '
          'Then: ${decades.skip(1).map((e) => "the ${e['decade']}s").join(', ')}.'),
      if (genres.isNotEmpty) ...[
        const SizedBox(height: 26),
        _kicker('Top genres', const Color(0xFF9be15d)),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final g in genres)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: Colors.white24),
              ),
              child: Text(title('${g['genre']}'),
                  style: const TextStyle(color: Colors.white, fontSize: 15)),
            ),
        ]),
      ],
    ]);
  }

  Widget _newToYou() {
    final na = _d!['new_artists'] as Map;
    final list = ((na['top'] as List?) ?? const []).cast<Map>();
    final sp = _d!['spotify'] as Map?;
    return _slide(const [Color(0xFF0a2a5c), Color(0xFF0a0e27)], [
      _kicker('New to you', _cyan),
      _big('${na['count']} artists', size: 52),
      _body(sp != null
          ? 'You\'d never played them before ${widget.year}, not once in your Spotify years either.'
          : 'You\'d never played them before ${widget.year}.'),
      const SizedBox(height: 18),
      for (var k = 0; k < list.length; k++)
        _row(k + 1, _art(_api.getArtistImageUrl(list[k]['artist_id']), size: 44, round: true),
            '${list[k]['name']}', '', '${_n(list[k]['plays'])} plays'),
    ]);
  }

  Widget _spotify() {
    final sp = _d!['spotify'] as Map;
    final first = DateTime.tryParse('${sp['first']}');
    final last = DateTime.tryParse('${sp['last']}');
    final years = (first != null && last != null) ? last.year - first.year : null;
    final thisYear = (sp['this_year'] ?? 0) as num;
    return _slide(const [Color(0xFF0f2a17), Color(0xFF0a0e27)], [
      _kicker('Goodbye, Spotify', const Color(0xFF1ed760)),
      if (years != null) _big('$years years', size: 60),
      _body('${_n(sp['plays_all_time'])} plays on Spotify'
          '${first != null && last != null ? ', from ${first.year} until ${_months[last.month - 1]} ${last.day}, ${last.year}' : ''}.'),
      const SizedBox(height: 26),
      _kicker('Hello, NASRadio', _cyan),
      _big(thisYear == 0 ? 'All ${widget.year}' : '${widget.year}', size: 40),
      _body(thisYear == 0
          ? 'Every song this year came from your own library. Your first full year on NASRadio.'
          : 'The year you moved to your own library.'),
    ]);
  }

  Widget _podcasts() {
    final pc = _d!['podcasts'] as Map;
    final top = ((pc['top'] as List?) ?? const []).cast<Map>();
    return _slide(const [Color(0xFF2a0a4d), Color(0xFF0a0e27)], [
      _kicker('In your ears', _purple),
      _big('${_n((pc['minutes'] as num) / 60)} hours', size: 56),
      _body('of podcasts: ${pc['episodes']} episodes, ${pc['finished']} played to the end.'),
      const SizedBox(height: 18),
      for (var k = 0; k < top.length; k++)
        _row(k + 1, const Icon(Icons.podcasts, color: _purple, size: 28), '${top[k]['title']}',
            '${top[k]['episodes']} episodes', '~${_n((top[k]['minutes'] as num) / 60)} h'),
    ]);
  }

  Widget _books() {
    final books = (_d!['audiobooks'] as List).cast<Map>();
    final minutes = books.fold<num>(0, (s, b) => s + (b['minutes'] as num));
    return _slide(const [Color(0xFF2a1a0a), Color(0xFF0a0e27)], [
      _kicker('Between the songs', _amber),
      _big('${_n(minutes / 60)} hours', size: 56),
      _body('of audiobooks.'),
      const SizedBox(height: 18),
      for (final b in books)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            const Icon(Icons.menu_book, color: _amber),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                '${b['title']}${b['author'] != null ? ' by ${b['author']}' : ''}',
                style: const TextStyle(color: Colors.white, fontSize: 17),
              ),
            ),
            Text(b['finished'] == true ? 'Finished' : 'In progress',
                style: const TextStyle(color: Colors.white60, fontSize: 13)),
          ]),
        ),
    ]);
  }

  Widget _outro() {
    final t = _d!['totals'] as Map;
    final artist = (_d!['top_artists'] as List?)?.cast<Map>().firstOrNull;
    final song = (_d!['top_songs'] as List?)?.cast<Map>().firstOrNull;
    return _slide(const [Color(0xFF1b1046), Color(0xFF0d1b2a)], [
      _kicker("That's a wrap", _purple),
      _big('${widget.year}', size: 96),
      const SizedBox(height: 10),
      if (artist != null) _body('Top artist: ${artist['name']}'),
      if (song != null) _body('Top song: "${song['title']}" by ${song['artist']}'),
      _body('${_n(t['minutes'])} minutes of music'),
      const SizedBox(height: 26),
      Text('See you in ${widget.year + 1}.',
          style: const TextStyle(color: _cyan, fontSize: 22, fontWeight: FontWeight.w700)),
    ]);
  }
}

/// One card in the deck and the song that plays under it.
class _Card {
  final Widget Function() build;
  final int? song;
  const _Card(this.build, this.song);
}

/// Fades and slides a line in, [index] steps after the card opens.
class _Reveal extends StatelessWidget {
  final int index;
  final Widget child;
  const _Reveal({required this.index, required this.child});

  @override
  Widget build(BuildContext context) {
    const step = 90, run = 420;
    final total = run + index * step;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: total),
      curve: Interval((index * step) / total, 1, curve: Curves.easeOutCubic),
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(offset: Offset(0, 18 * (1 - t)), child: child),
      ),
      child: child,
    );
  }
}

/// A big number counting up from 0.
class _CountUp extends StatelessWidget {
  final int value;
  final double size;
  const _CountUp({required this.value, required this.size});

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: value.toDouble()),
        duration: const Duration(milliseconds: 1800),
        curve: Curves.easeOutCubic,
        builder: (context, v, _) => Text(_n(v),
            style: TextStyle(
                color: Colors.white, fontSize: size, fontWeight: FontWeight.w800, height: 1.05)),
      );
}

/// The artist's photo, blurred and slowly drifting behind the card.
class _Backdrop extends StatelessWidget {
  final String url;
  const _Backdrop(this.url);

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(begin: 1.0, end: 1.18),
        duration: const Duration(seconds: 14),
        builder: (context, scale, child) => Transform.scale(scale: scale, child: child),
        child: Opacity(
          opacity: 0.32,
          child: ImageFiltered(
            imageFilter: ui.ImageFilter.blur(sigmaX: 28, sigmaY: 28),
            child: CachedNetworkImage(
              imageUrl: url,
              fit: BoxFit.cover,
              errorWidget: (_, __, ___) => const SizedBox.shrink(),
            ),
          ),
        ),
      );
}

/// Clips under the cards: two players crossfading, each clip starting at the
/// song's loudest stretch (its waveform) so it lands on a chorus, not an intro.
class _ClipPlayer {
  final ApiService api;
  _ClipPlayer(this.api);

  final _a = AudioPlayer();
  final _b = AudioPlayer();
  bool _aActive = false;
  int? _song;
  bool muted = false;
  Timer? _fade;
  static const _volume = 0.85;
  static const _window = 20; // seconds of loudest audio to aim for

  AudioPlayer get _active => _aActive ? _a : _b;

  void toggleMute() {
    muted = !muted;
    _active.setVolume(muted ? 0 : _volume);
  }

  Future<void> play(int? songId) async {
    if (songId == null || songId <= 0 || songId == _song) return;
    _song = songId;
    final incoming = _aActive ? _b : _a;
    final outgoing = _active;
    try {
      await incoming.setVolume(0);
      await incoming.setSourceUrl(api.getStreamUrl(songId));
      final dur = await incoming.getDuration();
      final start = await _loudest(songId, dur);
      if (_song != songId) return; // the deck moved on while this loaded
      if (start != null) await incoming.seek(start);
      await incoming.resume();
    } catch (_) {
      return;
    }
    _aActive = !_aActive;
    _crossfade(outgoing, incoming);
  }

  Future<Duration?> _loudest(int songId, Duration? dur) async {
    if (dur == null || dur.inSeconds < 40) return null;
    try {
      final w = await api.getWaveform(songId).timeout(const Duration(seconds: 6));
      if (w.length < 50) return Duration(seconds: (dur.inSeconds * 0.3).round());
      final win = (w.length * _window / dur.inSeconds).clamp(1, w.length).toInt();
      var sum = 0.0;
      for (var i = 0; i < win; i++) {
        sum += w[i];
      }
      var best = sum, at = 0;
      for (var i = win; i < w.length; i++) {
        sum += w[i] - w[i - win];
        if (sum > best) {
          best = sum;
          at = i - win + 1;
        }
      }
      final secs = dur.inSeconds * at / w.length;
      // A few seconds early, so the loud part arrives as the fade completes.
      return Duration(seconds: (secs - 3).clamp(0, dur.inSeconds - 25).round());
    } catch (_) {
      return Duration(seconds: (dur.inSeconds * 0.3).round());
    }
  }

  void _crossfade(AudioPlayer out, AudioPlayer inn) {
    _fade?.cancel();
    const steps = 18;
    var k = 0;
    _fade = Timer.periodic(const Duration(milliseconds: 50), (t) {
      k++;
      final f = k / steps;
      inn.setVolume(muted ? 0 : _volume * f);
      out.setVolume(_volume * (1 - f));
      if (k >= steps) {
        t.cancel();
        out.stop();
      }
    });
  }

  void dispose() {
    _fade?.cancel();
    _a.dispose();
    _b.dispose();
  }
}
