import '../services/auth_http_client.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../models/audiobook.dart';
import '../services/api_service.dart';
import '../services/audio_player_service.dart';

/// One audiobook: cover, author / narrator / series, your progress, Resume
/// or Play, Start over, the description and the chapter list (tap a chapter
/// to play from there).
class AudiobookDetailScreen extends StatefulWidget {
  final Audiobook audiobook;
  final AudioPlayerService audioPlayerService;

  const AudiobookDetailScreen(
      {super.key, required this.audiobook, required this.audioPlayerService});

  @override
  State<AudiobookDetailScreen> createState() => _AudiobookDetailScreenState();
}

class _Chapter {
  final int index;
  final int start;
  final int? end;
  final String title;
  _Chapter(this.index, this.start, this.end, this.title);
}

class _AudiobookDetailScreenState extends State<AudiobookDetailScreen> with RequestScopeMixin {
  final ApiService _api = ApiService();
  late Audiobook _book;
  List<_Chapter> _chapters = [];
  bool _descExpanded = false;

  AudioPlayerService get _player => widget.audioPlayerService;
  bool get _isThisPlaying =>
      _player.isPlayingAudiobook && _player.currentSong?.id == _book.id;

  @override
  void initState() {
    super.initState();
    _book = widget.audiobook;
    _player.addListener(_onPlayer);
    scoped(_load);
  }

  @override
  void dispose() {
    _player.removeListener(_onPlayer);
    super.dispose();
  }

  void _onPlayer() {
    if (mounted && _isThisPlaying) setState(() {});
  }

  Future<void> _load() async {
    try {
      final data = await _api.getAudiobook(_book.id);
      final book = Audiobook.fromJson(
          (data['book'] as Map).cast<String, dynamic>());
      final chapters = ((data['chapters'] as List?) ?? const []).map((c) {
        final m = (c as Map).cast<String, dynamic>();
        return _Chapter(
          (m['order_index'] as num?)?.toInt() ?? 0,
          (m['start_time_seconds'] as num?)?.toInt() ?? 0,
          (m['end_time_seconds'] as num?)?.toInt(),
          (m['title'] as String?) ?? '',
        );
      }).toList();
      if (!mounted) return;
      setState(() {
        _book = book;
        _chapters = chapters;
      });
    } catch (_) {
      // Keep what the shelf handed us; the chapter list just stays empty.
    }
  }

  /// Where this user is: live while this book plays, else the saved spot.
  int get _positionSec =>
      _isThisPlaying ? _player.position.inSeconds : _book.song.playedPosition;

  int _chapterAt(int sec) {
    for (var i = _chapters.length - 1; i >= 0; i--) {
      if (sec >= _chapters[i].start) return i;
    }
    return -1;
  }

  Future<void> _play({Duration? from}) async {
    await _player.playAudiobook(_book.song, from: from);
  }

  Future<void> _startOver() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Start over?'),
        content: Text('Play "${_book.title}" from the beginning. '
            'Your saved spot is cleared.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Start over')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _api.resetAudiobookProgress(_book.id);
    } catch (_) {}
    await _play(from: Duration.zero);
    _load();
  }

  String _fmt(int sec) {
    final h = sec ~/ 3600;
    final m = (sec % 3600) ~/ 60;
    final s = sec % 60;
    return h > 0
        ? '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}'
        : '$m:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final pos = _positionSec;
    final dur = _book.song.duration;
    final started = pos > 0 && !_book.isFinished;
    final current = _chapterAt(pos);
    final playing = _isThisPlaying && _player.isPlaying;
    final wide = MediaQuery.of(context).size.width >= 720;

    final cover = ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: CachedNetworkImage(
        imageUrl: _api.getArtworkUrl(_book.albumId, fit: 320),
        width: wide ? 260 : 220,
        height: wide ? 260 : 220,
        fit: BoxFit.cover,
        errorWidget: (_, __, ___) => Container(
          width: 220,
          height: 220,
          color: const Color(0xFF1b2838),
          child: const Icon(Icons.menu_book, size: 64, color: Colors.white38),
        ),
      ),
    );

    final facts = Column(
      crossAxisAlignment:
          wide ? CrossAxisAlignment.start : CrossAxisAlignment.center,
      children: [
        Text(_book.title,
            textAlign: wide ? TextAlign.start : TextAlign.center,
            style: const TextStyle(
                color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold)),
        const SizedBox(height: 6),
        Text('by ${_book.author}',
            style: const TextStyle(color: Colors.white70, fontSize: 15)),
        if (_book.narrator != null && _book.narrator!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text('Narrated by ${_book.narrator}',
                textAlign: wide ? TextAlign.start : TextAlign.center,
                style: const TextStyle(color: Colors.white54, fontSize: 13)),
          ),
        const SizedBox(height: 6),
        Text(
          [
            if (_book.series != null)
              '${_book.series}${_book.seriesLabel != null ? ' · ${_book.seriesLabel}' : ''}',
            _book.lengthLabel,
            if (_book.year != null) '${_book.year}',
          ].join('  ·  '),
          textAlign: wide ? TextAlign.start : TextAlign.center,
          style: const TextStyle(color: Colors.white54, fontSize: 13),
        ),
        const SizedBox(height: 14),
        if (started || _isThisPlaying) ...[
          SizedBox(
            width: 320,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: dur > 0 ? (pos / dur).clamp(0.0, 1.0) : 0,
                minHeight: 5,
                backgroundColor: Colors.white12,
                color: const Color(0xFF00d4ff),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            [
              '${_fmt((dur - pos).clamp(0, dur))} left',
              if (current >= 0) _chapters[current].title,
            ].join('  ·  '),
            textAlign: wide ? TextAlign.start : TextAlign.center,
            style: const TextStyle(color: Colors.white60, fontSize: 13),
          ),
          const SizedBox(height: 12),
        ],
        Wrap(
          spacing: 10,
          runSpacing: 8,
          alignment: wide ? WrapAlignment.start : WrapAlignment.center,
          children: [
            FilledButton.icon(
              style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF00d4ff),
                  foregroundColor: Colors.black,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 22, vertical: 14)),
              onPressed: () {
                if (_isThisPlaying) {
                  _player.togglePlayPause();
                } else {
                  _play();
                }
              },
              icon: Icon(playing ? Icons.pause : Icons.play_arrow),
              label: Text(playing
                  ? 'Pause'
                  : _isThisPlaying
                      ? 'Play'
                      : _book.isFinished
                          ? 'Play again'
                          : started
                              ? 'Resume'
                              : 'Play'),
            ),
            if (started || _book.isFinished)
              OutlinedButton.icon(
                onPressed: _startOver,
                icon: const Icon(Icons.replay),
                label: const Text('Start over'),
              ),
          ],
        ),
      ],
    );

    return Scaffold(
      backgroundColor: const Color(0xFF0a1929),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0d1b2a),
        title: Text(_book.series ?? 'Audiobook', overflow: TextOverflow.ellipsis),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            children: [
              if (wide)
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  cover,
                  const SizedBox(width: 24),
                  Expanded(child: facts),
                ])
              else ...[
                Center(child: cover),
                const SizedBox(height: 16),
                facts,
              ],
              if (_book.description != null && _book.description!.isNotEmpty) ...[
                const SizedBox(height: 22),
                InkWell(
                  onTap: () => setState(() => _descExpanded = !_descExpanded),
                  child: Text(
                    _book.description!,
                    maxLines: _descExpanded ? null : 4,
                    overflow:
                        _descExpanded ? TextOverflow.visible : TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: Colors.white70, fontSize: 14, height: 1.4),
                  ),
                ),
                if (!_descExpanded)
                  const Text('More',
                      style: TextStyle(color: Color(0xFF00d4ff), fontSize: 13)),
              ],
              if (_chapters.isNotEmpty) ...[
                const SizedBox(height: 22),
                Text('${_chapters.length} chapters',
                    style: const TextStyle(
                        color: Colors.white,
                        fontSize: 17,
                        fontWeight: FontWeight.bold)),
                const SizedBox(height: 6),
                for (var i = 0; i < _chapters.length; i++)
                  ListTile(
                    dense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                    leading: i == current && (started || _isThisPlaying)
                        ? const Icon(Icons.graphic_eq, color: Color(0xFF00d4ff))
                        : Text('${i + 1}',
                            style: const TextStyle(color: Colors.white38)),
                    title: Text(
                      _chapters[i].title,
                      style: TextStyle(
                        color: i == current && (started || _isThisPlaying)
                            ? const Color(0xFF00d4ff)
                            : Colors.white,
                      ),
                    ),
                    trailing: Text(_fmt(_chapters[i].start),
                        style: const TextStyle(color: Colors.white38, fontSize: 12)),
                    onTap: () => _play(from: Duration(seconds: _chapters[i].start)),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
