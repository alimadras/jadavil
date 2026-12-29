// Level of detail for the zoomable timeline. Pure Dart, unit-tested.
//
// The visible range is cut into buckets on an absolute grid of power-of-two
// day sizes, about one label wide. Each bucket shows its most relevant
// event as a label and the next few as dots; the rest stay hidden until
// you zoom in. Buckets nest as you zoom (a bucket splits into two), so an
// event never disappears by zooming in: it can only gain detail.

import 'dart:math' as math;

import 'package:jadavil/timeline/timeline_item.dart';

enum NodeTier { label, dot }

class LodNode {
  const LodNode(this.item, this.tier, this.x, this.bucketLeft, this.bucketRight);
  final TimelineItem item;
  final NodeTier tier;

  /// Pixel position of the event's day.
  final double x;

  /// Pixel bounds of its bucket: a label stays inside them, so labels of
  /// neighbouring buckets never overlap.
  final double bucketLeft, bucketRight;
}

/// Bucket size in days: the smallest power of two at least [bucketPx] wide.
int bucketDaysFor(double spanDays, double widthPx, {double bucketPx = 120}) {
  final pxPerDay = widthPx / spanDays;
  final days = bucketPx / pxPerDay;
  if (days <= 1) return 1;
  return 1 << (math.log(days) / math.ln2).ceil();
}

int _floorDiv(int a, int b) => (a / b).floor();

List<LodNode> layoutLod(
  Iterable<TimelineItem> items, {
  required double start,
  required double end,
  required double widthPx,
  double bucketPx = 120,
  int dotsPerBucket = 3,
}) {
  final span = end - start;
  if (span <= 0 || widthPx <= 0) return const [];
  final size = bucketDaysFor(span, widthPx, bucketPx: bucketPx);
  final pxPerDay = widthPx / span;
  final buckets = <int, List<TimelineItem>>{};
  for (final it in items) {
    if (it.jdn < start || it.jdn > end) continue;
    buckets.putIfAbsent(_floorDiv(it.jdn, size), () => []).add(it);
  }
  final out = <LodNode>[];
  final keys = buckets.keys.toList()..sort();
  for (final k in keys) {
    final list = buckets[k]!..sort(compareTimelineItems);
    final left = (k * size - start) * pxPerDay;
    final right = ((k + 1) * size - start) * pxPerDay;
    for (var i = 0; i < list.length && i <= dotsPerBucket; i++) {
      final it = list[i];
      out.add(LodNode(it, i == 0 ? NodeTier.label : NodeTier.dot, (it.jdn + 0.5 - start) * pxPerDay,
          left, right));
    }
  }
  return out;
}

/// An aligned range of 2^level days: what the app fetches and caches.
class Tile {
  const Tile(this.level, this.index);
  final int level;
  final int index;
  int get size => 1 << level;
  int get start => index * size;
  int get end => start + size - 1;
  String get key => '$level:$index';
  @override
  bool operator ==(Object o) => o is Tile && o.level == level && o.index == index;
  @override
  int get hashCode => Object.hash(level, index);
  @override
  String toString() => 'Tile($key)';
}

/// The tiles (one level, at least one view wide) that cover [start, end].
/// Each holds the top events of its range, so a tile is "the detail at this
/// zoom" for its part of the axis.
List<Tile> tilesFor(double start, double end, {int minLevel = 5}) {
  final span = math.max(1.0, end - start);
  final level = math.max(minLevel, (math.log(span) / math.ln2).ceil());
  final size = 1 << level;
  final first = _floorDiv(start.floor(), size);
  final last = _floorDiv(end.ceil(), size);
  return [for (var i = first; i <= last; i++) Tile(level, i)];
}

/// Relevance tiers for colour and size: 1 (great events) to 3.
int relevanceTier(double r) => r >= 0.75 ? 1 : (r >= 0.45 ? 2 : 3);
