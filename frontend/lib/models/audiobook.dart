import 'song.dart';

/// An audiobook from /api/audiobooks: the playable [song] (source_type
/// 'audiobook', played_position = this user's spot) plus the book facts.
class Audiobook {
  final Song song;
  final String author;
  final String? narrator;
  final String? series;
  final double? seriesIndex;
  final bool isCompanion;
  final String? subtitle;
  final String? description;
  final String? publisher;
  final int? year;
  final String? genre;
  final int chapterCount;
  final DateTime? addedAt;
  final DateTime? progressAt;

  Audiobook({
    required this.song,
    required this.author,
    this.narrator,
    this.series,
    this.seriesIndex,
    this.isCompanion = false,
    this.subtitle,
    this.description,
    this.publisher,
    this.year,
    this.genre,
    this.chapterCount = 0,
    this.addedAt,
    this.progressAt,
  });

  factory Audiobook.fromJson(Map<String, dynamic> json) {
    final b = (json['book'] as Map?)?.cast<String, dynamic>() ?? const {};
    double? idx;
    final rawIdx = b['series_index'];
    if (rawIdx is num) idx = rawIdx.toDouble();
    return Audiobook(
      song: Song.fromJson(json),
      author: (b['author'] as String?) ?? (json['artist_name'] as String? ?? ''),
      narrator: b['narrator'] as String?,
      series: b['series'] as String?,
      seriesIndex: idx,
      isCompanion: b['is_companion'] == true,
      subtitle: b['subtitle'] as String?,
      description: b['description'] as String?,
      publisher: b['publisher'] as String?,
      year: b['year'] is int ? b['year'] as int : null,
      genre: b['genre'] as String?,
      chapterCount: b['chapter_count'] is int ? b['chapter_count'] as int : 0,
      addedAt: DateTime.tryParse(b['added_at'] as String? ?? ''),
      progressAt: DateTime.tryParse(b['progress_at'] as String? ?? ''),
    );
  }

  int get id => song.id;
  String get title => song.title;
  int get albumId => song.albumId;
  Duration get duration => Duration(seconds: song.duration);
  Duration get position => Duration(seconds: song.playedPosition);
  bool get isFinished => song.isCompleted;
  bool get isStarted => song.playedPosition > 0 && !song.isCompleted;

  /// 0..1 through the book.
  double get progress => song.duration > 0
      ? (song.playedPosition / song.duration).clamp(0.0, 1.0)
      : 0.0;

  /// "Book 6", "Companion", or null for a standalone book.
  String? get seriesLabel {
    if (isCompanion) return 'Companion';
    final i = seriesIndex;
    if (i == null) return null;
    return 'Book ${i == i.roundToDouble() ? i.toInt() : i}';
  }

  /// "7h 05m left" / "12m left".
  String get remainingLabel {
    final left = song.duration - song.playedPosition;
    if (left <= 0) return 'Finished';
    final h = left ~/ 3600;
    final m = (left % 3600) ~/ 60;
    return h > 0 ? '${h}h ${m.toString().padLeft(2, '0')}m left' : '${m}m left';
  }

  /// "15h 10m" total length.
  String get lengthLabel {
    final h = song.duration ~/ 3600;
    final m = (song.duration % 3600) ~/ 60;
    return h > 0 ? '${h}h ${m.toString().padLeft(2, '0')}m' : '${m}m';
  }
}
