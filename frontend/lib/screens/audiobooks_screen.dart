import '../services/auth_http_client.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../models/audiobook.dart';
import '../services/api_service.dart';
import '../services/audio_player_service.dart';
import '../services/auth_service.dart';
import 'audiobook_detail_screen.dart';

/// Library > Books: Continue listening, then every author's series as rows
/// of covers (Book 1, 2, 3 ..., companions after). Tap a cover for the book
/// page; tap a Continue card to pick up where you left off.
class AudiobooksScreen extends StatefulWidget {
  final AudioPlayerService audioPlayerService;

  const AudiobooksScreen({super.key, required this.audioPlayerService});

  @override
  State<AudiobooksScreen> createState() => _AudiobooksScreenState();
}

class _AudiobooksScreenState extends State<AudiobooksScreen> with RequestScopeMixin {
  final ApiService _api = ApiService();
  List<Audiobook> _books = [];
  List<int> _continueIds = [];
  bool _loading = true;
  String? _error;
  int? _lastPlayingBookId;

  @override
  void initState() {
    super.initState();
    scoped(_load);
    widget.audioPlayerService.addListener(_onPlayer);
  }

  @override
  void dispose() {
    widget.audioPlayerService.removeListener(_onPlayer);
    super.dispose();
  }

  /// Refresh the shelf when a book starts or stops, so Continue listening
  /// and the progress bars stay current.
  void _onPlayer() {
    final s = widget.audioPlayerService;
    final id = s.isPlayingAudiobook ? s.currentSong?.id : null;
    if (id != _lastPlayingBookId) {
      _lastPlayingBookId = id;
      Future.delayed(const Duration(seconds: 2), () {
        if (mounted) _load(quiet: true);
      });
    }
  }

  Future<void> _load({bool quiet = false}) async {
    if (!quiet) {
      setState(() {
        _loading = _books.isEmpty;
        _error = null;
      });
    }
    try {
      final data = await _api.getAudiobooks();
      final books = ((data['books'] as List?) ?? const [])
          .map((j) => Audiobook.fromJson((j as Map).cast<String, dynamic>()))
          .toList();
      final cont = ((data['continue'] as List?) ?? const [])
          .map((e) => e is int ? e : int.tryParse('$e') ?? -1)
          .toList();
      if (!mounted) return;
      setState(() {
        _books = books;
        _continueIds = cont;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        if (_books.isEmpty) _error = '$e';
      });
    }
  }

  Future<void> _rescan() async {
    try {
      await _api.scanAudiobooks();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Looking for new books... pull down in a minute to refresh.')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Rescan failed: $e')));
    }
  }

  void _openBook(Audiobook book) {
    Navigator.of(context)
        .push(MaterialPageRoute(
          builder: (_) => AudiobookDetailScreen(
            audiobook: book,
            audioPlayerService: widget.audioPlayerService,
          ),
        ))
        .then((_) => _load(quiet: true));
  }

  Future<void> _resume(Audiobook book) async {
    await widget.audioPlayerService.playAudiobook(book.song);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.menu_book, size: 48, color: Colors.white38),
            const SizedBox(height: 12),
            Text("Couldn't load your books.\n$_error",
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70)),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: _load, child: const Text('Try again')),
          ]),
        ),
      );
    }
    final byId = {for (final b in _books) b.id: b};
    final cont = _continueIds.map((id) => byId[id]).whereType<Audiobook>().toList();

    // author -> series (null = standalone) -> books, in the server's order.
    final authors = <String, Map<String?, List<Audiobook>>>{};
    for (final b in _books) {
      authors.putIfAbsent(b.author, () => {}).putIfAbsent(b.series, () => []).add(b);
    }
    final isAdmin = AuthService.instance.isAdmin;

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 0),
            child: Row(children: [
              Text('${_books.length} books',
                  style: const TextStyle(color: Colors.white54, fontSize: 13)),
              const Spacer(),
              if (isAdmin)
                TextButton.icon(
                  onPressed: _rescan,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('Rescan'),
                ),
            ]),
          ),
          if (_books.isEmpty)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Text(
                'No audiobooks yet. Put them in the audiobooks folder on the '
                'NAS (Author / Series / Book) and tap Rescan.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white60),
              ),
            ),
          if (cont.isNotEmpty) ...[
            _sectionTitle('Continue listening'),
            SizedBox(
              height: 236,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: cont.length,
                separatorBuilder: (_, __) => const SizedBox(width: 14),
                itemBuilder: (_, i) => _ContinueCard(
                  book: cont[i],
                  coverUrl: _api.getArtworkThumbUrl(cont[i].albumId),
                  onTap: () => _resume(cont[i]),
                  onOpen: () => _openBook(cont[i]),
                ),
              ),
            ),
          ],
          for (final author in authors.entries) ...[
            _sectionTitle(author.key, big: true),
            for (final series in author.value.entries) ...[
              if (series.key != null || author.value.length > 1)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                  child: Text(series.key ?? 'Standalone',
                      style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 14,
                          fontWeight: FontWeight.w600)),
                ),
              SizedBox(
                height: 214,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: series.value.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 12),
                  itemBuilder: (_, i) => _BookCover(
                    book: series.value[i],
                    coverUrl: _api.getArtworkThumbUrl(series.value[i].albumId),
                    onTap: () => _openBook(series.value[i]),
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _sectionTitle(String text, {bool big = false}) => Padding(
        padding: EdgeInsets.fromLTRB(16, big ? 20 : 14, 16, 8),
        child: Text(text,
            style: TextStyle(
                color: Colors.white,
                fontSize: big ? 20 : 17,
                fontWeight: FontWeight.bold)),
      );
}

class _Cover extends StatelessWidget {
  final String url;
  final double size;
  const _Cover({required this.url, required this.size});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: CachedNetworkImage(
        imageUrl: url,
        width: size,
        height: size,
        memCacheWidth: (size * 2).round(),
        fit: BoxFit.cover,
        placeholder: (_, __) => Container(
            width: size, height: size, color: const Color(0xFF1b2838)),
        errorWidget: (_, __, ___) => Container(
          width: size,
          height: size,
          color: const Color(0xFF1b2838),
          child: const Icon(Icons.menu_book, color: Colors.white38, size: 40),
        ),
      ),
    );
  }
}

class _BookCover extends StatelessWidget {
  final Audiobook book;
  final String coverUrl;
  final VoidCallback onTap;
  const _BookCover({required this.book, required this.coverUrl, required this.onTap});

  @override
  Widget build(BuildContext context) {
    const size = 140.0;
    return SizedBox(
      width: size,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Stack(children: [
              _Cover(url: coverUrl, size: size),
              if (book.isStarted || book.isFinished)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: ClipRRect(
                    borderRadius:
                        const BorderRadius.vertical(bottom: Radius.circular(8)),
                    child: LinearProgressIndicator(
                      value: book.isFinished ? 1 : book.progress,
                      minHeight: 4,
                      backgroundColor: Colors.black45,
                      color: book.isFinished
                          ? Colors.greenAccent
                          : const Color(0xFF00d4ff),
                    ),
                  ),
                ),
              if (book.isFinished)
                const Positioned(
                  top: 6,
                  right: 6,
                  child: Icon(Icons.check_circle, color: Colors.greenAccent, size: 20),
                ),
            ]),
            const SizedBox(height: 6),
            Text(book.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 13)),
            if (book.seriesLabel != null)
              Text(book.seriesLabel!,
                  style: const TextStyle(color: Colors.white54, fontSize: 12)),
          ],
        ),
      ),
    );
  }
}

class _ContinueCard extends StatelessWidget {
  final Audiobook book;
  final String coverUrl;
  final VoidCallback onTap;
  final VoidCallback onOpen;
  const _ContinueCard(
      {required this.book,
      required this.coverUrl,
      required this.onTap,
      required this.onOpen});

  @override
  Widget build(BuildContext context) {
    const size = 150.0;
    return SizedBox(
      width: size,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        onLongPress: onOpen,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Stack(alignment: Alignment.center, children: [
              _Cover(url: coverUrl, size: size),
              Container(
                decoration: const BoxDecoration(
                    color: Colors.black54, shape: BoxShape.circle),
                padding: const EdgeInsets.all(6),
                child: const Icon(Icons.play_arrow, color: Colors.white, size: 30),
              ),
            ]),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: book.progress,
                minHeight: 3,
                backgroundColor: Colors.white12,
                color: const Color(0xFF00d4ff),
              ),
            ),
            const SizedBox(height: 4),
            Text(book.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 13)),
            Row(children: [
              Expanded(
                child: Text(book.remainingLabel,
                    style: const TextStyle(color: Colors.white54, fontSize: 12)),
              ),
              InkWell(
                onTap: onOpen,
                child: const Padding(
                  padding: EdgeInsets.all(2),
                  child: Icon(Icons.info_outline, color: Colors.white38, size: 16),
                ),
              ),
            ]),
          ],
        ),
      ),
    );
  }
}
