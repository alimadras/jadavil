import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'package:jadavil/models/event.dart';

/// Which calendar a day-of-year query matches on.
enum DayBasis { western, hijri }

/// SQLite persistence (`jadavil.db`). **The only place the database is
/// opened**; add queries as methods here. Falls back to an in-memory store
/// on web and wherever `openDatabase` fails (widget tests), the same as
/// Lisanish.
///
/// Events are cached as the server's JSON payload plus the columns the app
/// queries on (day of year in both calendars, jdn, relevance), so the payload
/// shape can grow without a schema bump. `day_fetches` records which days
/// have been pulled with `today`; `refresh` only keeps those days current.
class DBHelper {
  DBHelper._();
  static final DBHelper instance = DBHelper._();

  static const int _dbVersion = 1;
  static const String _dbFile = 'jadavil.db';

  static const String _eventsSql = '''
    CREATE TABLE events (
      id INTEGER PRIMARY KEY,
      category TEXT NOT NULL,
      section TEXT NOT NULL,
      selected INTEGER NOT NULL DEFAULT 0,
      greg_m INTEGER NOT NULL,
      greg_d INTEGER NOT NULL,
      hijri_m INTEGER,
      hijri_d INTEGER,
      jdn INTEGER,
      relevance REAL NOT NULL DEFAULT 0,
      status TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      payload TEXT NOT NULL
    )
  ''';

  static const List<String> _indexes = [
    'CREATE INDEX idx_events_greg ON events (greg_m, greg_d)',
    'CREATE INDEX idx_events_hijri ON events (hijri_m, hijri_d)',
    'CREATE INDEX idx_events_jdn ON events (jdn, relevance)',
  ];

  static const String _dayFetchesSql = '''
    CREATE TABLE day_fetches (
      basis TEXT NOT NULL,
      month INTEGER NOT NULL,
      day INTEGER NOT NULL,
      fetched_at INTEGER NOT NULL,
      PRIMARY KEY (basis, month, day)
    )
  ''';

  Database? _db;
  bool _broken = false;

  // In-memory fallback.
  final Map<int, Map<String, Object?>> _memEvents = {};
  final Map<String, int> _memFetches = {};

  /// Bumped after any write, so open pages can re-query.
  final ValueNotifier<int> changes = ValueNotifier<int>(0);

  Future<Database?> _open() async {
    if (_broken || kIsWeb) return null;
    if (_db != null) return _db;
    try {
      final dir = await getApplicationDocumentsDirectory();
      _db = await openDatabase(
        p.join(dir.path, _dbFile),
        version: _dbVersion,
        onCreate: (db, _) async {
          await db.execute(_eventsSql);
          for (final s in _indexes) {
            await db.execute(s);
          }
          await db.execute(_dayFetchesSql);
        },
      );
      return _db;
    } catch (_) {
      _broken = true;
      return null;
    }
  }

  static Map<String, Object?> _row(Map<String, dynamic> json) {
    final date = (json['date'] as Map).cast<String, dynamic>();
    final hijri = date['hijri'] is Map ? date['hijri'] as Map : null;
    return {
      'id': (json['id'] as num).toInt(),
      'category': json['category'] as String? ?? 'event',
      'section': json['section'] as String? ?? 'general',
      'selected': json['selected'] == true ? 1 : 0,
      'greg_m': (date['month'] as num).toInt(),
      'greg_d': (date['day'] as num).toInt(),
      'hijri_m': (hijri?['m'] as num?)?.toInt(),
      'hijri_d': (hijri?['d'] as num?)?.toInt(),
      'jdn': (date['jdn'] as num?)?.toInt(),
      'relevance': (json['relevance'] as num?)?.toDouble() ?? 0,
      'status': json['status'] as String? ?? 'pending',
      'updated_at': json['updated_at'] as String? ?? '',
      'payload': jsonEncode(json),
    };
  }

  /// Insert or replace server event payloads.
  Future<void> upsertEvents(List<Map<String, dynamic>> events) async {
    if (events.isEmpty) return;
    final rows = [for (final e in events) _row(e)];
    final db = await _open();
    if (db == null) {
      for (final r in rows) {
        _memEvents[r['id'] as int] = r;
      }
    } else {
      final batch = db.batch();
      for (final r in rows) {
        batch.insert('events', r, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit(noResult: true);
    }
    changes.value++;
  }

  Future<void> deleteEvents(List<int> ids) async {
    if (ids.isEmpty) return;
    final db = await _open();
    if (db == null) {
      ids.forEach(_memEvents.remove);
    } else {
      final batch = db.batch();
      for (final id in ids) {
        batch.delete('events', where: 'id = ?', whereArgs: [id]);
      }
      await batch.commit(noResult: true);
    }
    changes.value++;
  }

  /// Replace a day's cached events with a fresh server answer: rows of that
  /// day the server no longer returns are dropped.
  Future<void> replaceDay(DayBasis basis, int month, int day,
      List<Map<String, dynamic>> events) async {
    final keep = {for (final e in events) (e['id'] as num).toInt()};
    final stale = [
      for (final e in await eventsOnDay(basis, month, day))
        if (!keep.contains(e.id)) e.id,
    ];
    await deleteEvents(stale);
    await upsertEvents(events);
    await markDayFetched(basis, month, day);
  }

  /// Events cached for a day of the year, featured first, then by relevance.
  /// Hijri basis leaves out recurring observances (they have no Hijri day).
  Future<List<HistEvent>> eventsOnDay(DayBasis basis, int month, int day,
      {Set<EventCategory>? categories}) async {
    final mCol = basis == DayBasis.hijri ? 'hijri_m' : 'greg_m';
    final dCol = basis == DayBasis.hijri ? 'hijri_d' : 'greg_d';
    final cats = categories?.map((c) => c.name).toList();
    final db = await _open();
    List<Map<String, Object?>> rows;
    if (db == null) {
      rows = _memEvents.values
          .where((r) =>
              r[mCol] == month &&
              r[dCol] == day &&
              (cats == null || cats.contains(r['category'])))
          .toList()
        ..sort(_compare);
    } else {
      final where = StringBuffer('$mCol = ? AND $dCol = ?');
      final args = <Object?>[month, day];
      if (cats != null) {
        where.write(' AND category IN (${List.filled(cats.length, '?').join(', ')})');
        args.addAll(cats);
      }
      rows = await db.query('events',
          columns: ['payload'],
          where: where.toString(),
          whereArgs: args,
          orderBy: 'selected DESC, relevance DESC, id');
    }
    return [for (final r in rows) _decode(r)];
  }

  Future<HistEvent?> eventById(int id) async {
    final db = await _open();
    if (db == null) {
      final r = _memEvents[id];
      return r == null ? null : _decode(r);
    }
    final rows = await db.query('events',
        columns: ['payload'], where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isEmpty ? null : _decode(rows.first);
  }

  /// Ids already cached, out of [ids].
  Future<Set<int>> cachedIds(Iterable<int> ids) async {
    final list = ids.toList();
    if (list.isEmpty) return {};
    final db = await _open();
    if (db == null) return list.where(_memEvents.containsKey).toSet();
    final out = <int>{};
    for (var i = 0; i < list.length; i += 500) {
      final chunk = list.sublist(i, i + 500 > list.length ? list.length : i + 500);
      final rows = await db.query('events',
          columns: ['id'],
          where: 'id IN (${List.filled(chunk.length, '?').join(', ')})',
          whereArgs: chunk);
      out.addAll(rows.map((r) => r['id'] as int));
    }
    return out;
  }

  Future<void> markDayFetched(DayBasis basis, int month, int day) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final db = await _open();
    if (db == null) {
      _memFetches['${basis.name}-$month-$day'] = now;
      return;
    }
    await db.insert(
        'day_fetches',
        {'basis': basis.name, 'month': month, 'day': day, 'fetched_at': now},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// When the day was last pulled from the server, or null if never.
  Future<DateTime?> dayFetchedAt(DayBasis basis, int month, int day) async {
    final db = await _open();
    int? ms;
    if (db == null) {
      ms = _memFetches['${basis.name}-$month-$day'];
    } else {
      final rows = await db.query('day_fetches',
          columns: ['fetched_at'],
          where: 'basis = ? AND month = ? AND day = ?',
          whereArgs: [basis.name, month, day]);
      ms = rows.isEmpty ? null : rows.first['fetched_at'] as int;
    }
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  /// Whether a server event belongs to a day the user has cached, so
  /// `refresh` can skip events for days never opened.
  Future<bool> isDayCached(Map<String, dynamic> json) async {
    final r = _row(json);
    if (await dayFetchedAt(DayBasis.western, r['greg_m'] as int, r['greg_d'] as int) != null) {
      return true;
    }
    final hm = r['hijri_m'] as int?, hd = r['hijri_d'] as int?;
    return hm != null && hd != null && await dayFetchedAt(DayBasis.hijri, hm, hd) != null;
  }

  /// Test hook: use (and empty) the in-memory store. Widget tests must call
  /// it: opening the real database does file I/O that never completes under
  /// the test's fake clock, so `pumpAndSettle` would time out.
  @visibleForTesting
  void useMemoryForTest() {
    _broken = true;
    _db = null;
    _memEvents.clear();
    _memFetches.clear();
  }

  static int _compare(Map<String, Object?> a, Map<String, Object?> b) {
    final s = (b['selected'] as int).compareTo(a['selected'] as int);
    if (s != 0) return s;
    final r = (b['relevance'] as double).compareTo(a['relevance'] as double);
    if (r != 0) return r;
    return (a['id'] as int).compareTo(b['id'] as int);
  }

  static HistEvent _decode(Map<String, Object?> r) => HistEvent.fromJson(
      (jsonDecode(r['payload'] as String) as Map).cast<String, dynamic>());
}
