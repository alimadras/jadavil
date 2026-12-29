import 'package:jadavil/models/event.dart';

/// One node on the timeline: the compact row the `range` op returns.
class TimelineItem {
  const TimelineItem({
    required this.id,
    required this.category,
    required this.title,
    required this.jdn,
    this.year,
    this.precision = 'day',
    required this.relevance,
    this.selected = false,
    this.status = 'pending',
    this.placeName,
    this.country,
    this.region,
    this.section = 'general',
  });

  final int id;
  final String category;
  final String title;
  final int jdn;
  final int? year;
  final String precision;
  final double relevance;
  final bool selected;
  final String status;
  final String? placeName;
  final String? country;
  final String? region;
  final String section;

  factory TimelineItem.fromJson(Map<String, dynamic> j) {
    final p = j['place'] as Map?;
    return TimelineItem(
      id: (j['id'] as num).toInt(),
      category: j['category'] as String? ?? 'event',
      title: j['title'] as String? ?? '',
      jdn: (j['jdn'] as num).toInt(),
      year: (j['year'] as num?)?.toInt(),
      precision: j['precision'] as String? ?? 'day',
      relevance: (j['relevance'] as num?)?.toDouble() ?? 0,
      selected: j['selected'] == true,
      status: j['status'] as String? ?? 'pending',
      placeName: p?['name'] as String?,
      country: p?['country'] as String?,
      region: p?['region'] as String?,
      section: j['section'] as String? ?? 'general',
    );
  }

  /// From a cached full event (offline fallback). Null for undated ones.
  static TimelineItem? fromEvent(HistEvent e) {
    final jdn = e.date.jdn;
    if (jdn == null || e.date.recurring) return null;
    return TimelineItem(
      id: e.id,
      category: e.category.name,
      title: e.title,
      jdn: jdn,
      year: e.date.displayYear,
      precision: e.date.precision.name,
      relevance: e.relevance,
      selected: e.selected,
      status: e.status.name,
      placeName: e.place?.name,
      country: e.place?.country,
      region: e.place?.region,
      section: e.section,
    );
  }
}

/// The server's order: Fatimid first, then relevance desc, selected, id. The level of
/// detail depends on both sides agreeing, so keep them in step.
int compareTimelineItems(TimelineItem a, TimelineItem b) {
  // Fatimid history first (only approved readers ever have such rows), so a
  // more famous general event never hides it when zoomed out.
  final fa = a.section == 'fatimid', fb = b.section == 'fatimid';
  if (fa != fb) return fa ? -1 : 1;
  final r = b.relevance.compareTo(a.relevance);
  if (r != 0) return r;
  if (a.selected != b.selected) return a.selected ? -1 : 1;
  return a.id.compareTo(b.id);
}
