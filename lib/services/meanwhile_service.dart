import 'package:flutter/foundation.dart';

import 'package:jadavil/models/event.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/timeline/timeline_item.dart';

const _daysPerYear = 365.2425;

/// How many events of the wider world stand beside a Fatimi one.
const kMeanwhileCount = 6;

final _fatimi = RegExp(r'\bfatimi(?:d|ds)?\b', caseSensitive: false);
final _name = RegExp(r'\p{Lu}[\p{L}]{3,}', unicode: true);
const _commonNames = {'Death', 'Birth', 'Battle', 'King', 'Emperor', 'Empire', 'First', 'Second'};

/// The names in a title: two events sharing two of them tell one story.
Set<String> _names(String title) =>
    {for (final m in _name.allMatches(title)) m[0]!}.difference(_commonNames);

/// From [items] around day [jdn]: the best known, a year further away
/// costing a little, and varied: at most two from a country, three from a
/// region, two births or deaths, and one telling of a story. Fatimi history
/// itself is not "the world", whatever section it is in. In time order.
List<TimelineItem> pickMeanwhile(Iterable<TimelineItem> items, int jdn, {int count = kMeanwhileCount}) {
  double score(TimelineItem i) => i.relevance - 0.04 * (i.jdn - jdn).abs() / _daysPerYear;
  final ranked = [
    for (final i in items)
      if (i.section == 'general' && i.category != 'observance' && !_fatimi.hasMatch(i.title)) (i, score(i)),
  ]..sort((a, b) {
      final c = b.$2.compareTo(a.$2);
      return c != 0 ? c : a.$1.id.compareTo(b.$1.id);
    });
  final out = <TimelineItem>[];
  final seen = <String, int>{};
  final told = <Set<String>>[];
  bool full(String? key, int most) => key != null && (seen[key] ?? 0) >= most;
  for (final (i, _) in ranked) {
    if (out.length == count) break;
    final country = i.country == null ? null : 'country:${i.country}';
    final region = i.region == null ? null : 'region:${i.region}';
    final life = i.category == 'event' ? null : 'life';
    if (full(country, 2) || full(region, 3) || full(life, 2)) continue;
    final names = _names(i.title);
    if (told.any((t) => t.intersection(names).length >= 2)) continue;
    told.add(names);
    out.add(i);
    for (final k in [country, region, life]) {
      if (k != null) seen[k] = (seen[k] ?? 0) + 1;
    }
  }
  return out
    ..sort((a, b) {
      final c = a.jdn.compareTo(b.jdn);
      return c != 0 ? c : a.id.compareTo(b.id);
    });
}

/// What else was happening in the world around a Fatimi event: general
/// events within [_near] years (the `range` op), or [_far] when those are few.
class MeanwhileService {
  MeanwhileService._();
  static final MeanwhileService instance = MeanwhileService._();

  static const _near = 5;
  static const _far = 20;
  static const _few = 3;

  final Map<int, List<TimelineItem>> _done = {};
  final Map<int, Future<List<TimelineItem>>> _inflight = {};

  /// Only dated Fatimi events have a "meanwhile".
  static bool appliesTo(HistEvent e) => e.section == 'fatimid' && e.date.jdn != null && !e.date.recurring;

  /// Already worked out for this day, or null.
  List<TimelineItem>? cached(int jdn) => _done[jdn];

  Future<List<TimelineItem>> around(int jdn) {
    final done = _done[jdn];
    if (done != null) return Future.value(done);
    // A block body: returning the removed future would make it wait for itself.
    return _inflight[jdn] ??= _around(jdn).whenComplete(() {
      _inflight.remove(jdn);
    });
  }

  Future<List<TimelineItem>> _around(int jdn) async {
    var online = true;
    Future<List<TimelineItem>> within(int years) async {
      final days = (years * _daysPerYear).round();
      try {
        final b = await SyncService.instance.call({
          'op': 'range',
          'start_jdn': jdn - days,
          'end_jdn': jdn + days,
          'limit': 120,
          'sections': ['general'],
        });
        return pickMeanwhile([
          for (final j in (b['items'] as List? ?? const []))
            TimelineItem.fromJson((j as Map).cast<String, dynamic>()),
        ], jdn);
      } catch (_) {
        // Offline: whatever this phone has, asked again next time.
        online = false;
        final saved = await DBHelper.instance.eventsInJdnRange(jdn - days, jdn + days);
        return pickMeanwhile([for (final e in saved) TimelineItem.fromEvent(e)].whereType<TimelineItem>(), jdn);
      }
    }

    var picked = await within(_near);
    if (picked.length < _few) picked = await within(_far);
    if (online) _done[jdn] = picked;
    return picked;
  }

  @visibleForTesting
  void resetForTest() {
    _done.clear();
    _inflight.clear();
  }
}
