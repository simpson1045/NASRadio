import 'dart:math' as math;

import 'package:flutter/material.dart';

/// A brief rain or snow shower over the screen: the Easter egg behind the
/// home screen's weather (simpson1045, Dec 4, 2026: tap the weather while it's
/// raining or snowing and "a brief little rain or snow shower happens").
/// Drops start above the top edge, fall through once, and the whole thing
/// fades out at the end; [onDone] fires when it's over.
///
/// Every drop's position is a pure function of elapsed time, so a frame
/// allocates nothing and only the painter repaints.
class WeatherShower extends StatefulWidget {
  final bool rain;
  final VoidCallback? onDone;

  const WeatherShower({super.key, required this.rain, this.onDone});

  @override
  State<WeatherShower> createState() => _WeatherShowerState();
}

class _Drop {
  final double x0, delay, size, speed, drift, sway, phase, opacity;
  const _Drop(this.x0, this.delay, this.size, this.speed, this.drift,
      this.sway, this.phase, this.opacity);
}

class _WeatherShowerState extends State<WeatherShower>
    with SingleTickerProviderStateMixin {
  late final AnimationController _clock;
  late final List<_Drop> _drops;
  late final double _seconds;

  @override
  void initState() {
    super.initState();
    final rng = math.Random();
    final rain = widget.rain;
    _seconds = rain ? 3.5 : 5.0;
    // Drops keep starting for the first part, so it builds and tapers.
    final spawn = _seconds * 0.55;
    _drops = List.generate(rain ? 180 : 70, (_) {
      final depth = rng.nextDouble(); // 0 = far: small, slow, faint
      return _Drop(
        rng.nextDouble(),
        rng.nextDouble() * spawn,
        rain ? 9 + depth * 11 : 1.2 + depth * 2.4,
        rain ? 900 + depth * 700 : 160 + depth * 170, // logical px / s
        rain ? 0 : 8 + rng.nextDouble() * 16,
        0.6 + rng.nextDouble() * 1.2,
        rng.nextDouble() * math.pi * 2,
        rain ? 0.25 + depth * 0.35 : 0.35 + depth * 0.55,
      );
    });
    _clock = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: (_seconds * 1000).round()),
    )..forward().whenComplete(() => widget.onDone?.call());
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: CustomPaint(
        size: Size.infinite,
        painter: _ShowerPainter(_drops, _clock, _seconds, widget.rain),
      ),
    );
  }
}

class _ShowerPainter extends CustomPainter {
  final List<_Drop> drops;
  final AnimationController clock;
  final double seconds;
  final bool rain;
  final Paint _paint = Paint()
    ..strokeCap = StrokeCap.round
    ..strokeWidth = 1.4;

  _ShowerPainter(this.drops, this.clock, this.seconds, this.rain)
      : super(repaint: clock);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final t = clock.value * seconds;
    // Whole shower fades over its last 0.8 s.
    final fade = ((seconds - t) / 0.8).clamp(0.0, 1.0);
    // Rain slants a little, like wind.
    const slant = 0.18;
    for (final d in drops) {
      final age = t - d.delay;
      if (age <= 0) continue;
      final y = -20 + d.speed * age;
      if (y > size.height + 20) continue;
      final alpha = d.opacity * fade;
      if (rain) {
        final x = d.x0 * (size.width + 80) - 40 - y * slant;
        _paint.color = const Color(0xFFbae6fd).withOpacity(alpha);
        canvas.drawLine(Offset(x, y),
            Offset(x + d.size * slant, y - d.size), _paint);
      } else {
        final x = d.x0 * size.width + math.sin(age * d.sway + d.phase) * d.drift;
        _paint.color = Colors.white.withOpacity(alpha);
        canvas.drawCircle(Offset(x, y), d.size, _paint);
      }
    }
  }

  @override
  bool shouldRepaint(_ShowerPainter old) => false;
}
