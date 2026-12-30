import 'package:jadavil/services/sync_service.dart';

/// One event in a thread, as the `chronology` / `thread` ops send it: just
/// enough for a line (the full event loads when it is opened).
class ThreadItem {
  const ThreadItem({
    required this.id,
    required this.title,
    required this.category,
    required this.section,
    this.year,
    this.hijriYear,
    this.precision,
    this.jdn,
  });

  final int id;
  final String title;
  final String category;
  final String section;

  /// Historical year (-44 = 44 BCE).
  final int? year;
  final int? hijriYear;
  final String? precision;
  final int? jdn;

  /// "1187", "44 BCE", "c. 1500".
  String get yearLabel {
    final y = year;
    if (y == null) return '';
    final s = y < 0 ? '${-y} BCE' : '$y';
    return precision == 'approximate' ? 'c. $s' : s;
  }

  factory ThreadItem.fromJson(Map<String, dynamic> j) => ThreadItem(
        id: (j['id'] as num).toInt(),
        title: j['title'] as String? ?? '',
        category: j['category'] as String? ?? 'event',
        section: j['section'] as String? ?? 'general',
        year: (j['year'] as num?)?.toInt(),
        hijriYear: (j['hijri_year'] as num?)?.toInt(),
        precision: j['precision'] as String?,
        jdn: (j['jdn'] as num?)?.toInt(),
      );
}

/// Where a thread comes from: readers' story links, a shared Wikipedia
/// topic (a war, a dynasty), or a shared person.
enum ThreadKind {
  readers('readers'),
  topic('topic'),
  person('person');

  const ThreadKind(this.wire);
  final String wire;

  static ThreadKind parse(String? s) => values.firstWhere((k) => k.wire == s, orElse: () => topic);
}

/// A thread an event is part of: its title, how many events it holds, this
/// event's place in it ([position], 0-based) and the neighbours around it
/// ([events] starts at index [offset] of the thread).
class ThreadSummary {
  const ThreadSummary({
    required this.kind,
    required this.id,
    required this.title,
    this.subtitle,
    required this.total,
    required this.position,
    required this.offset,
    required this.events,
  });

  final ThreadKind kind;

  /// Topic or person id; for [ThreadKind.readers], an event of the story.
  final int id;
  final String title;
  final String? subtitle;
  final int total;
  final int position;
  final int offset;
  final List<ThreadItem> events;

  factory ThreadSummary.fromJson(Map<String, dynamic> j) => ThreadSummary(
        kind: ThreadKind.parse(j['kind'] as String?),
        id: (j['id'] as num).toInt(),
        title: j['title'] as String? ?? '',
        subtitle: j['subtitle'] as String?,
        total: (j['total'] as num?)?.toInt() ?? 0,
        position: (j['position'] as num?)?.toInt() ?? 0,
        offset: (j['offset'] as num?)?.toInt() ?? 0,
        events: [
          for (final e in (j['events'] as List? ?? const []))
            ThreadItem.fromJson((e as Map).cast<String, dynamic>()),
        ],
      );
}

/// A whole thread in time order (`thread` op), for stepping through it.
class FullThread {
  const FullThread({required this.kind, required this.id, required this.title, this.subtitle, required this.events});
  final ThreadKind kind;
  final int id;
  final String title;
  final String? subtitle;
  final List<ThreadItem> events;
}

/// Chronology: the threads an event belongs to (online; the server builds
/// them from shared topics, shared people and readers' story links).
class ChronologyService {
  ChronologyService._();
  static final ChronologyService instance = ChronologyService._();

  Future<List<ThreadSummary>> threadsOf(int eventId, {int perSide = 3}) async {
    final body = await SyncService.instance.call({'op': 'chronology', 'event_id': eventId, 'per_side': perSide});
    return [
      for (final t in (body['threads'] as List? ?? const []))
        ThreadSummary.fromJson((t as Map).cast<String, dynamic>()),
    ];
  }

  Future<FullThread> thread(ThreadKind kind, int id) async {
    final body = await SyncService.instance.call({'op': 'thread', 'kind': kind.wire, 'id': id});
    return FullThread(
      kind: kind,
      id: id,
      title: body['title'] as String? ?? '',
      subtitle: body['subtitle'] as String?,
      events: [
        for (final e in (body['events'] as List? ?? const []))
          ThreadItem.fromJson((e as Map).cast<String, dynamic>()),
      ],
    );
  }
}
