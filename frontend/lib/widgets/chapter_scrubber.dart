import 'package:flutter/material.dart';

import '../models/song_chapter.dart';
import 'chaptered_slider.dart';

/// Two scrubbers for anything with chapters (audiobooks, chaptered podcasts):
/// a big one for the CURRENT chapter (on a 15-hour book a pixel of the whole
/// is ~30 s; inside a 12-minute chapter it's ~1 s, so you can aim), and a thin
/// one for the whole book underneath for big jumps. Nov 24, 2026, simpson1045's idea.
///
/// Drags seek once, when released: continuous seeking is fine locally but
/// fires a burst of commands at a remote-controlled device.
class ChapterScrubber extends StatefulWidget {
  final List<SongChapter> chapters;
  final Duration position;
  final Duration duration;
  final Color accent;
  final ValueChanged<Duration> onSeek;

  /// Opens the full chapter list (button at the end of the title line).
  final VoidCallback? onOpenChapters;

  const ChapterScrubber({
    super.key,
    required this.chapters,
    required this.position,
    required this.duration,
    required this.accent,
    required this.onSeek,
    this.onOpenChapters,
  });

  @override
  State<ChapterScrubber> createState() => _ChapterScrubberState();
}

class _ChapterScrubberState extends State<ChapterScrubber> {
  double? _dragChapter; // seconds into the chapter while dragging
  double? _dragBook; // seconds into the book while dragging
  int? _dragChapterIndex; // chapter pinned while its scrubber is dragged

  static String _fmt(num secs) {
    final s = secs.round().clamp(0, 1 << 31);
    final h = s ~/ 3600;
    final m = (s % 3600) ~/ 60;
    final ss = s % 60;
    return h > 0
        ? '$h:${m.toString().padLeft(2, '0')}:${ss.toString().padLeft(2, '0')}'
        : '$m:${ss.toString().padLeft(2, '0')}';
  }

  static String _hm(num secs) {
    final s = secs.round().clamp(0, 1 << 31);
    final h = s ~/ 3600;
    final m = (s % 3600) ~/ 60;
    return h > 0 ? '${h}h ${m.toString().padLeft(2, '0')}m' : '${m}m';
  }

  int _indexAt(double sec) {
    final ch = widget.chapters;
    for (var i = ch.length - 1; i >= 0; i--) {
      if (sec >= ch[i].startTimeSeconds) return i;
    }
    return 0;
  }

  @override
  Widget build(BuildContext context) {
    final ch = widget.chapters;
    final total = widget.duration.inMilliseconds / 1000.0;
    final livePos = (widget.position.inMilliseconds / 1000.0).clamp(0.0, total > 0 ? total : 0.0);
    final bookPos = _dragBook ?? livePos;

    final idx = _dragChapterIndex ?? _indexAt(bookPos);
    final start = ch[idx].startTimeSeconds.toDouble();
    double end = idx + 1 < ch.length
        ? ch[idx + 1].startTimeSeconds.toDouble()
        : (ch[idx].endTimeSeconds?.toDouble() ?? total);
    if (end <= start) end = total > start ? total : start + 1;
    final len = end - start;
    final inChapter = (_dragChapter ?? (bookPos - start)).clamp(0.0, len);
    final title = (ch[idx].title ?? '').trim();

    const grey = TextStyle(fontSize: 12, color: Colors.grey);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              if (widget.onOpenChapters != null) const SizedBox(width: 32),
              Expanded(
                child: Text(
                  '${idx + 1} of ${ch.length}${title.isNotEmpty ? '  ·  $title' : ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 13,
                      color: widget.accent,
                      fontWeight: FontWeight.w600),
                ),
              ),
              if (widget.onOpenChapters != null)
                SizedBox(
                  width: 32,
                  height: 28,
                  child: IconButton(
                    padding: EdgeInsets.zero,
                    iconSize: 20,
                    tooltip: 'Chapters',
                    icon: Icon(Icons.list_alt, color: widget.accent),
                    onPressed: widget.onOpenChapters,
                  ),
                ),
            ],
          ),
        ),
        // The chapter: the scrubber you aim with.
        ChapteredSlider(
          value: inChapter,
          max: len,
          chapters: const [],
          activeTrackColor: widget.accent,
          inactiveTrackColor: Colors.white.withValues(alpha: 0.15),
          thumbColor: widget.accent,
          onChanged: (v) => setState(() {
            _dragChapterIndex ??= idx;
            _dragChapter = v;
          }),
          onChangeEnd: (v) {
            widget.onSeek(Duration(milliseconds: ((start + v) * 1000).round()));
            setState(() {
              _dragChapter = null;
              _dragChapterIndex = null;
            });
          },
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(_fmt(inChapter), style: grey),
              Text('-${_fmt(len - inChapter)}', style: grey),
            ],
          ),
        ),
        // The whole book: thin, for big jumps, labels beside it (one row,
        // so the phone layout still fits without scrolling).
        Padding(
          padding: const EdgeInsets.only(left: 8, right: 8, top: 2),
          child: Row(
            children: [
              Text(_hm(bookPos), style: grey),
              Expanded(
                child: ChapteredSlider(
                  value: bookPos,
                  max: total > 0 ? total : 1,
                  chapters: ch,
                  trackHeight: 2,
                  thumbRadius: 4,
                  overlayRadius: 10,
                  activeTrackColor: widget.accent.withValues(alpha: 0.55),
                  inactiveTrackColor: Colors.white.withValues(alpha: 0.10),
                  thumbColor: widget.accent.withValues(alpha: 0.8),
                  onChanged: (v) => setState(() => _dragBook = v),
                  onChangeEnd: (v) {
                    widget.onSeek(Duration(milliseconds: (v * 1000).round()));
                    setState(() => _dragBook = null);
                  },
                ),
              ),
              Text('${_hm(total - bookPos)} left', style: grey),
            ],
          ),
        ),
      ],
    );
  }
}
