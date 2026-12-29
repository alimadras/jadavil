import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/timeline/timeline_item.dart';
import 'package:jadavil/timeline/timeline_lod.dart';

/// What the timeline shows: categories (empty = events, births, deaths) and
/// places (regions and countries are ORed; empty = everywhere).
@immutable
class TimelineFilter {
  const TimelineFilter(
      {this.categories = const {}, this.regions = const {}, this.countries = const {}, this.section});

  final Set<String> categories;
  final Set<String> regions;
  final Set<String> countries;

  /// One section only (the Fatimid history page); null = every section the
  /// reader may see. The server narrows it; it never widens access.
  final String? section;

  TimelineFilter inSection(String? s) =>
      TimelineFilter(categories: categories, regions: regions, countries: countries, section: s);

  bool get hasPlace => regions.isNotEmpty || countries.isNotEmpty;

  String get key =>
      '${(categories.toList()..sort()).join(',')}|${(regions.toList()..sort()).join(',')}|'
      '${(countries.toList()..sort()).join(',')}|${section ?? ''}';

  /// The same categories, for one region only (a lane).
  TimelineFilter lane(String region) =>
      TimelineFilter(categories: categories, regions: {region}, section: section);

  Map<String, Object?> toRequest() => {
        if (categories.isNotEmpty) 'categories': categories.toList()..sort(),
        if (regions.isNotEmpty) 'regions': regions.toList()..sort(),
        if (countries.isNotEmpty) 'countries': countries.toList()..sort(),
        if (section != null) 'sections': [section],
      };

  bool matches(TimelineItem i) =>
      (categories.isEmpty ? i.category != 'observance' : categories.contains(i.category)) &&
      (section == null || i.section == section) &&
      (!hasPlace || regions.contains(i.region) || countries.contains(i.country));

  @override
  bool operator ==(Object o) => o is TimelineFilter && o.key == key;
  @override
  int get hashCode => key.hashCode;
}

/// Tile cache for the timeline. Each (filter, tile) is fetched once per
/// session with the `range` op; the items of every fetched tile are kept,
/// and the level-of-detail layout picks what to show.
class TimelineService {
  TimelineService._();
  static final TimelineService instance = TimelineService._();

  /// Events per tile request. With buckets about one label wide, a tile one
  /// view wide shows well under this many nodes.
  static const tileLimit = 120;

  final Map<String, Map<int, TimelineItem>> _items = {};
  final Map<String, Set<String>> _done = {};
  final Map<String, Future<void>> _inflight = {};

  /// Bumped whenever new items arrive, so the page repaints.
  final ValueNotifier<int> version = ValueNotifier(0);

  /// Whether the last fetch failed (offline banner).
  final ValueNotifier<bool> offline = ValueNotifier(false);

  Iterable<TimelineItem> items(TimelineFilter f) => _items[f.key]?.values ?? const [];

  /// Fetch the tiles covering [start, end] that are not cached yet.
  Future<void> ensure(TimelineFilter f, double start, double end) async {
    final tiles = tilesFor(start, end);
    await Future.wait([for (final t in tiles) _tile(f, t)]);
  }

  Future<void> _tile(TimelineFilter f, Tile t) {
    final done = _done.putIfAbsent(f.key, () => {});
    if (done.contains(t.key)) return Future.value();
    final k = '${f.key}#${t.key}';
    return _inflight[k] ??= _fetch(f, t).whenComplete(() => _inflight.remove(k));
  }

  Future<void> _fetch(TimelineFilter f, Tile t) async {
    final bucket = _items.putIfAbsent(f.key, () => {});
    if (SyncService.instance.isConfigured) {
      try {
        final b = await SyncService.instance.call({
          'op': 'range',
          'start_jdn': t.start,
          'end_jdn': t.end,
          'limit': tileLimit,
          ...f.toRequest(),
        });
        for (final j in (b['items'] as List? ?? const [])) {
          final it = TimelineItem.fromJson((j as Map).cast<String, dynamic>());
          bucket[it.id] = it;
        }
        _done[f.key]!.add(t.key);
        offline.value = false;
        version.value++;
        return;
      } catch (_) {
        offline.value = true;
      }
    }
    // Offline or unconfigured: what the cache holds (not marked done, so
    // the tile is asked for again once the server answers).
    final cached = await DBHelper.instance.eventsInJdnRange(t.start, t.end, limit: tileLimit * 2);
    var added = false;
    for (final e in cached) {
      final it = TimelineItem.fromEvent(e);
      if (it != null && f.matches(it) && !bucket.containsKey(it.id)) {
        bucket[it.id] = it;
        added = true;
      }
    }
    if (added) version.value++;
  }

  List<Map<String, dynamic>>? _facets;

  /// Regions with their countries and counts, for the filter sheet.
  Future<List<Map<String, dynamic>>> placeFacets() async {
    if (_facets != null) return _facets!;
    final b = await SyncService.instance.call({'op': 'placeFacets'});
    return _facets = [for (final r in (b['regions'] as List? ?? const [])) (r as Map).cast<String, dynamic>()];
  }

  /// Forget every fetched tile (the reader's sections changed).
  void clear() {
    _items.clear();
    _done.clear();
    _facets = null;
    version.value++;
  }

  @visibleForTesting
  void resetForTest() {
    _items.clear();
    _done.clear();
    _inflight.clear();
    _facets = null;
    offline.value = false;
  }
}
