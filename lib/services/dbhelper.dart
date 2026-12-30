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

  static const int _dbVersion = 2;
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

  // v2: engagements. `outbox` is the outbound queue: one row per pending
  // engagement, keyed by okey (event:kind:ukey) so a later edit of the same
  // relevance mark / verdict / translation replaces the queued one. Rows
  // are deleted only once the server has answered for them. `mine` is the
  // reader's own engagements per event, as last known (server or local).
  static const List<String> _v2Sql = [
    '''
    CREATE TABLE outbox (
      okey TEXT PRIMARY KEY,
      client_id TEXT NOT NULL,
      event_id INTEGER NOT NULL,
      payload TEXT NOT NULL,
      created_at INTEGER NOT NULL,
      attempts INTEGER NOT NULL DEFAULT 0
    )
    ''',
    '''
    CREATE TABLE mine (
      event_id INTEGER NOT NULL,
      okey TEXT NOT NULL,
      payload TEXT NOT NULL,
      PRIMARY KEY (event_id, okey)
    )
    ''',
  ];

  Database? _db;
  bool _broken = false;

  // In-memory fallback.
  final Map<int, Map<String, Object?>> _memEvents = {};
  final Map<String, int> _memFetches = {};
  final Map<String, Map<String, Object?>> _memOutbox = {};
  final Map<int, Map<String, String>> _memMine = {};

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
          for (final s in _v2Sql) {
            await db.execute(s);
          }
        },
        // Non-destructive: only adds tables.
        onUpgrade: (db, from, to) async {
          if (from < 2) {
            for (final s in _v2Sql) {
              await db.execute(s);
            }
          }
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
    return decodeRows(rows);
  }

  /// A day can be hundreds of payloads: decoded on a background isolate in
  /// release builds, so swiping and the drawer keep their frames.
  static Future<List<HistEvent>> decodeRows(List<Map<String, Object?>> rows) async {
    if ((kReleaseMode || kProfileMode) && !kIsWeb && rows.length > 60) {
      final payloads = [for (final r in rows) r['payload'] as String];
      return compute(_decodePayloads, payloads);
    }
    return [for (final r in rows) _decode(r)];
  }

  static List<HistEvent> _decodePayloads(List<String> payloads) => [
        for (final p in payloads) HistEvent.fromJson((jsonDecode(p) as Map).cast<String, dynamic>()),
      ];

  /// Cached dated events between two JDNs, most relevant first (the
  /// timeline's offline fallback).
  Future<List<HistEvent>> eventsInJdnRange(int start, int end, {int limit = 300}) async {
    final db = await _open();
    List<Map<String, Object?>> rows;
    if (db == null) {
      rows = _memEvents.values.where((r) {
        final j = r['jdn'] as int?;
        return j != null && j >= start && j <= end;
      }).toList()
        ..sort((a, b) => (b['relevance'] as double).compareTo(a['relevance'] as double));
      if (rows.length > limit) rows = rows.sublist(0, limit);
    } else {
      rows = await db.query('events',
          columns: ['payload'],
          where: 'jdn BETWEEN ? AND ?',
          whereArgs: [start, end],
          orderBy: 'relevance DESC, selected DESC, id',
          limit: limit);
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

  /// The reader's sections changed (Fatimid access granted or ended):
  /// drop the cached rows of [section] (when access ended) and forget which
  /// days were fetched, so every day is asked for again with the new access.
  Future<void> resetSections({String? purge}) async {
    final db = await _open();
    if (db == null) {
      if (purge != null) _memEvents.removeWhere((_, r) => r['section'] == purge);
      _memFetches.clear();
    } else {
      if (purge != null) await db.delete('events', where: 'section = ?', whereArgs: [purge]);
      await db.delete('day_fetches');
    }
    changes.value++;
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
    final days = await fetchedDayKeys();
    return dayKeysOf(json).any(days.contains);
  }

  /// Every fetched day as `basis-month-day`, in one read.
  Future<Set<String>> fetchedDayKeys() async {
    final db = await _open();
    if (db == null) return _memFetches.keys.toSet();
    final rows = await db.query('day_fetches', columns: ['basis', 'month', 'day']);
    return {for (final r in rows) '${r['basis']}-${r['month']}-${r['day']}'};
  }

  /// The days (`basis-month-day`) a server event shows on, read straight
  /// from its date (no row building, no JSON encoding).
  static List<String> dayKeysOf(Map<String, dynamic> json) {
    final date = json['date'];
    if (date is! Map) return const [];
    final out = <String>[];
    final m = date['month'], d = date['day'];
    if (m is num && d is num) out.add('${DayBasis.western.name}-${m.toInt()}-${d.toInt()}');
    final h = date['hijri'];
    if (h is Map && h['m'] is num && h['d'] is num) {
      out.add('${DayBasis.hijri.name}-${(h['m'] as num).toInt()}-${(h['d'] as num).toInt()}');
    }
    return out;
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
    _memOutbox.clear();
    _memMine.clear();
  }

  // ---- engagements: outbound queue + the reader's own state ----

  /// Queue an engagement (replacing a queued one with the same [okey]).
  Future<void> enqueue(String okey, String clientId, int eventId, Map<String, Object?> item) async {
    final row = {
      'okey': okey,
      'client_id': clientId,
      'event_id': eventId,
      'payload': jsonEncode(item),
      'created_at': DateTime.now().millisecondsSinceEpoch,
      'attempts': 0,
    };
    final db = await _open();
    if (db == null) {
      _memOutbox[okey] = row;
    } else {
      await db.insert('outbox', row, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  /// Oldest queued engagements first: (okey, client_id, item).
  Future<List<({String okey, String clientId, Map<String, dynamic> item})>> outbox({int limit = 50}) async {
    final db = await _open();
    final List<Map<String, Object?>> rows;
    if (db == null) {
      rows = _memOutbox.values.toList()
        ..sort((a, b) => (a['created_at'] as int).compareTo(b['created_at'] as int));
    } else {
      rows = await db.query('outbox', orderBy: 'created_at, okey', limit: limit);
    }
    return [
      for (final r in rows.take(limit))
        (
          okey: r['okey'] as String,
          clientId: r['client_id'] as String,
          item: (jsonDecode(r['payload'] as String) as Map).cast<String, dynamic>(),
        ),
    ];
  }

  Future<int> outboxCount() async {
    final db = await _open();
    if (db == null) return _memOutbox.length;
    return Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM outbox')) ?? 0;
  }

  /// Drop answered rows, but only if they were not re-queued meanwhile
  /// (same okey, newer client_id) while the request was in flight.
  Future<void> dequeue(List<({String okey, String clientId})> done) async {
    if (done.isEmpty) return;
    final db = await _open();
    if (db == null) {
      for (final d in done) {
        if (_memOutbox[d.okey]?['client_id'] == d.clientId) _memOutbox.remove(d.okey);
      }
      return;
    }
    final batch = db.batch();
    for (final d in done) {
      batch.delete('outbox', where: 'okey = ? AND client_id = ?', whereArgs: [d.okey, d.clientId]);
    }
    await batch.commit(noResult: true);
  }

  Future<Set<String>> queuedKeys(int eventId) async {
    final db = await _open();
    if (db == null) {
      return {for (final r in _memOutbox.values) if (r['event_id'] == eventId) r['okey'] as String};
    }
    final rows = await db.query('outbox', columns: ['okey'], where: 'event_id = ?', whereArgs: [eventId]);
    return {for (final r in rows) r['okey'] as String};
  }

  /// Every relevance mark the reader made (event id -> 1..5), for the
  /// personal ranking.
  Future<Map<int, int>> relevanceMarks() async {
    final db = await _open();
    final out = <int, int>{};
    void take(int id, String payload) {
      final s = ((jsonDecode(payload) as Map)['score'] as num?)?.toInt();
      if (s != null) out[id] = s;
    }

    if (db == null) {
      _memMine.forEach((id, rows) {
        final p = rows['$id:relevance:'];
        if (p != null) take(id, p);
      });
    } else {
      final rows = await db.query('mine', where: 'okey LIKE ?', whereArgs: ['%:relevance:']);
      for (final r in rows) {
        take(r['event_id'] as int, r['payload'] as String);
      }
    }
    return out;
  }

  /// Events the reader said "I was there" to (on this phone).
  Future<Set<int>> witnessedIds() async {
    final db = await _open();
    if (db == null) {
      return {
        for (final e in _memMine.entries)
          if (e.value.containsKey('${e.key}:witness:')) e.key,
      };
    }
    final rows = await db.query('mine', columns: ['event_id'], where: 'okey LIKE ?', whereArgs: ['%:witness:']);
    return {for (final r in rows) r['event_id'] as int};
  }

  /// Cached events with these ids (missing ones are skipped).
  Future<List<HistEvent>> eventsByIds(Iterable<int> ids) async {
    final list = ids.toList();
    if (list.isEmpty) return const [];
    final db = await _open();
    if (db == null) {
      return [for (final id in list) if (_memEvents[id] != null) _decode(_memEvents[id]!)];
    }
    final out = <HistEvent>[];
    for (var i = 0; i < list.length; i += 500) {
      final chunk = list.sublist(i, i + 500 > list.length ? list.length : i + 500);
      final rows = await db.query('events',
          columns: ['payload'], where: 'id IN (${List.filled(chunk.length, '?').join(',')})', whereArgs: chunk);
      out.addAll(rows.map(_decode));
    }
    return out;
  }

  /// The reader's own engagements on an event, keyed by okey.
  Future<Map<String, Map<String, dynamic>>> mine(int eventId) async {
    final db = await _open();
    final Map<String, String> raw;
    if (db == null) {
      raw = Map.of(_memMine[eventId] ?? const {});
    } else {
      final rows = await db.query('mine', where: 'event_id = ?', whereArgs: [eventId]);
      raw = {for (final r in rows) r['okey'] as String: r['payload'] as String};
    }
    return raw.map((k, v) => MapEntry(k, (jsonDecode(v) as Map).cast<String, dynamic>()));
  }

  Future<void> putMine(int eventId, String okey, Map<String, Object?> payload) async {
    final db = await _open();
    if (db == null) {
      (_memMine[eventId] ??= {})[okey] = jsonEncode(payload);
    } else {
      await db.insert('mine', {'event_id': eventId, 'okey': okey, 'payload': jsonEncode(payload)},
          conflictAlgorithm: ConflictAlgorithm.replace);
    }
    changes.value++;
  }

  /// Replace an event's `mine` rows with the server's, keeping rows whose
  /// okey is in [keep] (still queued locally, so newer than the server).
  Future<void> replaceMine(int eventId, Map<String, Map<String, Object?>> rows, Set<String> keep) async {
    final current = await mine(eventId);
    final db = await _open();
    final merged = <String, String>{
      for (final e in current.entries)
        if (keep.contains(e.key)) e.key: jsonEncode(e.value),
      for (final e in rows.entries)
        if (!keep.contains(e.key)) e.key: jsonEncode(e.value),
    };
    if (db == null) {
      _memMine[eventId] = merged;
    } else {
      await db.transaction((txn) async {
        await txn.delete('mine', where: 'event_id = ?', whereArgs: [eventId]);
        for (final e in merged.entries) {
          await txn.insert('mine', {'event_id': eventId, 'okey': e.key, 'payload': e.value});
        }
      });
    }
    changes.value++;
  }

  /// Sign-out: forget the reader's queue and state.
  Future<void> clearEngagements() async {
    final db = await _open();
    if (db == null) {
      _memOutbox.clear();
      _memMine.clear();
    } else {
      await db.delete('outbox');
      await db.delete('mine');
    }
    changes.value++;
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
