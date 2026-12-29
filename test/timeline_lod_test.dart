import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';

import 'package:jadavil/calendar/hijri.dart';
import 'package:jadavil/timeline/time_axis.dart';
import 'package:jadavil/timeline/timeline_item.dart';
import 'package:jadavil/timeline/timeline_lod.dart';

TimelineItem item(int id, int jdn, double rel, {bool selected = false}) =>
    TimelineItem(id: id, category: 'event', title: 'e$id', jdn: jdn, relevance: rel, selected: selected);

void main() {
  group('level of detail', () {
    test('bucket size is a power of two at least a label wide', () {
      for (final span in [20.0, 365.0, 36525.0, 2e6]) {
        final b = bucketDaysFor(span, 400, bucketPx: 120);
        expect(b & (b - 1), 0, reason: 'power of two');
        expect(b * 400 / span, greaterThanOrEqualTo(120));
        expect(b * 400 / span, lessThan(240));
      }
      expect(bucketDaysFor(5, 1000), 1);
      expect(bucketDaysFor(10, 1000), 2);
    });

    test('one label per bucket: the most relevant; then dots; rest hidden', () {
      final items = [item(1, 1000, 0.2), item(2, 1001, 0.9), item(3, 1002, 0.5), item(4, 1003, 0.4),
                     item(5, 1004, 0.3), item(6, 1005, 0.1)];
      final nodes = layoutLod(items, start: 0, end: 4096, widthPx: 100, bucketPx: 100, dotsPerBucket: 3);
      expect(nodes.where((n) => n.tier == NodeTier.label).map((n) => n.item.id), [2]);
      expect(nodes.where((n) => n.tier == NodeTier.dot).map((n) => n.item.id), [3, 4, 5]);
    });

    test('ties: selected first, then lower id (the server order)', () {
      final items = [item(9, 10, 0.5), item(4, 11, 0.5), item(7, 12, 0.5, selected: true)];
      final nodes = layoutLod(items, start: 0, end: 4096, widthPx: 100, bucketPx: 100, dotsPerBucket: 2);
      expect(nodes.map((n) => n.item.id), [7, 4, 9]);
    });

    test('zooming in never hides an event that was shown', () {
      final rnd = math.Random(7);
      final items = [for (var i = 0; i < 2000; i++) item(i, 2000000 + rnd.nextInt(400000), rnd.nextDouble())];
      const w = 400.0;
      const centre = 2200000.0;
      Map<int, NodeTier> shown(double span) => {
            for (final n in layoutLod(items, start: centre - span / 2, end: centre + span / 2, widthPx: w))
              n.item.id: n.tier
          };
      var prev = shown(400000);
      for (var span = 200000.0; span > 100; span /= 2) {
        final next = shown(span);
        for (final e in prev.entries) {
          final jdn = items[e.key].jdn;
          if (jdn < centre - span / 2 || jdn > centre + span / 2) continue; // panned out of view
          expect(next.containsKey(e.key), isTrue, reason: 'event ${e.key} vanished at span $span');
          if (e.value == NodeTier.label) expect(next[e.key], NodeTier.label);
        }
        prev = next;
      }
    });

    test('two labels per bucket: top event above, the next below; zooming in still only adds', () {
      final items = [
        for (var i = 0; i < 400; i++)
          TimelineItem(id: i + 1, category: 'event', title: 'e$i', jdn: (i * 97) % 40000, relevance: (i * 37 % 100) / 100),
      ];
      final wide = layoutLod(items, start: 0, end: 40000, widthPx: 1000, labelsPerBucket: 2);
      final byBucket = <double, List<LodNode>>{};
      for (final n in wide.where((n) => n.tier == NodeTier.label)) {
        byBucket.putIfAbsent(n.bucketLeft, () => []).add(n);
      }
      for (final l in byBucket.values) {
        expect(l.map((n) => n.slot).toList(), l.length == 1 ? [0] : [0, 1]);
        if (l.length == 2) expect(compareTimelineItems(l[0].item, l[1].item), lessThan(0));
      }
      final narrow = layoutLod(items, start: 0, end: 20000, widthPx: 1000, labelsPerBucket: 2);
      final shownNarrow = {for (final n in narrow) n.item.id};
      for (final n in wide.where((n) => n.item.jdn <= 20000)) {
        expect(shownNarrow, contains(n.item.id));
      }
    });

    test('labels stay inside their own buckets, which do not overlap', () {
      final rnd = math.Random(3);
      final items = [for (var i = 0; i < 500; i++) item(i, rnd.nextInt(100000), rnd.nextDouble())];
      final labels = layoutLod(items, start: 0, end: 100000, widthPx: 1000)
          .where((n) => n.tier == NodeTier.label)
          .toList()
        ..sort((a, b) => a.bucketLeft.compareTo(b.bucketLeft));
      for (var i = 1; i < labels.length; i++) {
        expect(labels[i].bucketLeft, greaterThanOrEqualTo(labels[i - 1].bucketRight - 1e-6));
        expect(labels[i].bucketRight - labels[i].bucketLeft, greaterThanOrEqualTo(120 - 1e-6));
      }
      for (final n in labels) {
        expect(n.x, inInclusiveRange(n.bucketLeft, n.bucketRight));
      }
    });

    test('tiles: aligned, at least a view wide, covering the view', () {
      final tiles = tilesFor(-12345.5, 6789.2);
      expect(tiles.map((t) => t.level).toSet().length, 1);
      expect(tiles.first.size, greaterThanOrEqualTo(6789.2 + 12345.5));
      expect(tiles.first.start, lessThanOrEqualTo(-12346));
      expect(tiles.last.end, greaterThanOrEqualTo(6790));
      expect(tiles.length, lessThanOrEqualTo(3));
      for (final t in tiles) {
        expect(t.start % t.size, 0);
      }
      expect(tilesFor(0, 3).first.level, 5, reason: 'never smaller than a month');
    });
  });

  group('axis', () {
    final jan1453 = westernToJdn(1453, 1, 1).toDouble();

    test('millennia: round historical years, BCE without a year zero', () {
      final ticks = axisTicks(westernToJdn(-2999, 1, 1).toDouble(), westernToJdn(2026, 1, 1).toDouble(), 800,
          AxisCalendar.western);
      final labels = ticks.map((t) => t.label).toList();
      expect(labels, ['3000 BCE', '2000 BCE', '1000 BCE', '1000', '2000']);
      expect(ticks[1].jdn, westernToJdn(-1999, 1, 1), reason: '2000 BCE is astronomical -1999');
    });

    test('ticks keep their distance at every zoom', () {
      for (final span in [3e6, 365250.0, 36525.0, 3652.5, 365.0, 60.0, 14.0]) {
        final ticks = axisTicks(jan1453, jan1453 + span, 400, AxisCalendar.western);
        expect(ticks, isNotEmpty, reason: 'span $span');
        for (var i = 1; i < ticks.length; i++) {
          expect((ticks[i].jdn - ticks[i - 1].jdn) * 400 / span, greaterThanOrEqualTo(80 - 1), reason: 'span $span');
        }
      }
    });

    test('months, then days', () {
      final months = axisTicks(jan1453, jan1453 + 365, 800, AxisCalendar.western);
      expect(months.first.label, 'Jan 1453');
      expect(months.map((t) => t.label), contains('Jul'));
      final days = axisTicks(jan1453, jan1453 + 14, 800, AxisCalendar.western);
      expect(days.first.label, matches(RegExp(r'^\d Jan$')));
      expect(days.length, greaterThanOrEqualTo(6));
    });

    test('Hijri axis', () {
      final start = HijriCalendar.misri.toJdn(1, 1, 1).toDouble();
      final years = axisTicks(start - 3000, start + 365 * 1500, 400, AxisCalendar.hijri);
      expect(years.map((t) => t.label), contains('500 AH'));
      expect(axisYearLabel(0, AxisCalendar.hijri), '1 BH');
      final m = HijriCalendar.misri.toJdn(1446, 1, 1).toDouble();
      final months = axisTicks(m, m + 354, 800, AxisCalendar.hijri);
      expect(months.first.label, 'Moharram 1446 AH');
      expect(months.first.jdn, HijriCalendar.misri.toJdn(1446, 1, 1));
    });
  });
}
