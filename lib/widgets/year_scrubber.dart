import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:jadavil/models/event.dart';
import 'package:jadavil/theme.dart';

/// Observances (no year) first, then oldest to newest; ties by id.
int compareChronological(HistEvent a, HistEvent b) {
  final ja = a.date.recurring ? null : a.date.jdn;
  final jb = b.date.recurring ? null : b.date.jdn;
  if (ja == null && jb != null) return -1;
  if (jb == null && ja != null) return 1;
  if (ja != null && jb != null && ja != jb) return ja.compareTo(jb);
  return a.id.compareTo(b.id);
}

String scrubberLabel(HistEvent e) =>
    e.date.recurring || e.date.yearLabel == null ? 'Every year' : e.date.yearLabel!;

/// A strip under the home deck: one tick per card of the day, in time order
/// (gold once marked), and a thumb on the card in view. Tap or drag to jump
/// straight to a year. Ticks are evenly spaced, not to scale, so a day with
/// one card from 44 BCE and twenty from the 1900s stays usable.
class YearScrubber extends StatefulWidget {
  const YearScrubber({
    super.key,
    required this.events,
    required this.marked,
    required this.index,
    required this.onChanged,
  });

  /// In the deck's (chronological) order.
  final List<HistEvent> events;
  final Set<int> marked;
  final int index;
  final ValueChanged<int> onChanged;

  @override
  State<YearScrubber> createState() => _YearScrubberState();
}

class _YearScrubberState extends State<YearScrubber> {
  int? _dragging;

  static const _pad = 10.0;

  double _x(int i, double w) {
    final n = widget.events.length;
    return n <= 1 ? w / 2 : _pad + (w - 2 * _pad) * i / (n - 1);
  }

  int _indexAt(double x, double w) {
    final n = widget.events.length;
    if (n <= 1) return 0;
    final t = ((x - _pad) / (w - 2 * _pad)).clamp(0.0, 1.0);
    return (t * (n - 1)).round();
  }

  void _go(double x, double w) {
    final i = _indexAt(x, w);
    if (i != _dragging) {
      setState(() => _dragging = i);
      widget.onChanged(i);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ev = widget.events;
    final at = _dragging ?? widget.index;
    const muted = TextStyle(fontSize: 11, color: AppColors.onSurfaceMuted);
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth;
      final thumbX = _x(at, w);
      final label = scrubberLabel(ev[at]);
      const bubbleW = 96.0;
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (d) => _go(d.localPosition.dx, w),
        onTapUp: (_) => setState(() => _dragging = null),
        onHorizontalDragStart: (d) => _go(d.localPosition.dx, w),
        onHorizontalDragUpdate: (d) => _go(d.localPosition.dx, w),
        onHorizontalDragEnd: (_) => setState(() => _dragging = null),
        child: SizedBox(
          height: 58,
          child: Stack(clipBehavior: Clip.none, children: [
            Positioned(
              left: (thumbX - bubbleW / 2).clamp(0.0, math.max(0.0, w - bubbleW)),
              top: 0,
              width: bubbleW,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: AppColors.primary,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(label,
                      key: const ValueKey('scrubber_year'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11.5, color: AppColors.surface)),
                ),
              ),
            ),
            Positioned.fill(
              top: 20,
              bottom: 16,
              child: CustomPaint(
                painter: _TrackPainter(
                  xs: [for (var i = 0; i < ev.length; i++) _x(i, w)],
                  marked: [for (final e in ev) widget.marked.contains(e.id)],
                  thumb: thumbX,
                ),
              ),
            ),
            Positioned(left: 0, bottom: 0, child: Text(scrubberLabel(ev.first), style: muted)),
            Positioned(right: 0, bottom: 0, child: Text(scrubberLabel(ev.last), style: muted)),
          ]),
        ),
      );
    });
  }
}

class _TrackPainter extends CustomPainter {
  _TrackPainter({required this.xs, required this.marked, required this.thumb});
  final List<double> xs;
  final List<bool> marked;
  final double thumb;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    canvas.drawLine(Offset(xs.first, y), Offset(xs.last, y),
        Paint()
          ..color = AppColors.divider
          ..strokeWidth = 2);
    // A whole day can be hundreds of cards: thinner, shorter ticks when packed.
    final gap = xs.length > 1 ? (xs.last - xs.first) / (xs.length - 1) : 10.0;
    final dense = gap < 4;
    for (var i = 0; i < xs.length; i++) {
      final h = dense && !marked[i] ? 4.0 : 6.0;
      canvas.drawLine(Offset(xs[i], y - h), Offset(xs[i], y + h),
          Paint()
            ..color = marked[i] ? AppColors.accent : AppColors.onSurfaceMuted.withValues(alpha: dense ? 0.3 : 0.45)
            ..strokeWidth = dense ? (marked[i] ? 1.5 : 1.0) : (marked[i] ? 2.5 : 1.5));
    }
    canvas.drawCircle(Offset(thumb, y), 8, Paint()..color = AppColors.primary);
    canvas.drawCircle(Offset(thumb, y), 8,
        Paint()
          ..color = AppColors.surface
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
  }

  @override
  bool shouldRepaint(_TrackPainter old) => true;
}
