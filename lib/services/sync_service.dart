import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/models/event.dart';
import 'package:jadavil/services/dbhelper.dart';

/// Result of loading a day: the events to show and whether they came from
/// the server just now ([fresh]) or only from the local cache.
class LatestBatch {
  const LatestBatch(this.events, {required this.more, this.beforeId});
  final List<HistEvent> events;
  final bool more;
  final int? beforeId;
}

class DayResult {
  const DayResult(this.events, {required this.fresh, this.error});
  final List<HistEvent> events;
  final bool fresh;

  /// Set when the server could not be reached (events are then cached ones).
  final String? error;
}

/// All HTTP to `jadavil_api.php`. Every call is a POST of JSON `{op, ...}`
/// with the `X-Api-Key` baked in at build time
/// (`--dart-define=JADAVIL_API_KEY=...`). Without a key the app runs from the
/// local cache only.
///
/// Caching model: the Today page pulls one day at a time with `today` and
/// stores it ([DBHelper.replaceDay]). The first `today` answer also hands
/// back a refresh cursor; [refresh] then streams only later changes and
/// applies those that touch days already cached (plus tombstones).
class SyncService {
  SyncService._();
  static final SyncService instance = SyncService._();

  static const String apiUrl = String.fromEnvironment('JADAVIL_API_URL',
      defaultValue: 'https://msbhorizons.com/horizons/jadavil_api.php');
  static const String apiKey =
      String.fromEnvironment('JADAVIL_API_KEY', defaultValue: '');

  static const _kCursorKey = 'refresh_cursor_v1';
  static const _timeout = Duration(seconds: 20);

  /// A cached day older than this is re-pulled when shown.
  static const dayTtl = Duration(hours: 12);

  /// Replaceable for tests.
  @visibleForTesting
  http.Client client = http.Client();

  /// Test hook: pretend a key was compiled in.
  @visibleForTesting
  String? apiKeyOverride;

  String get _key => apiKeyOverride ?? apiKey;

  bool get isConfigured => _key.isNotEmpty;

  bool _refreshing = false;

  /// Boot hook (unawaited from main): bring cached days up to date.
  Future<void> hydrate() async {
    try {
      await refresh();
    } catch (_) {
      // Offline at boot is normal.
    }
  }

  /// Events for a day: cache first; then the server when the cache is
  /// missing, older than [dayTtl], or [force]d.
  Future<DayResult> loadDay(DayBasis basis, int month, int day,
      {bool force = false}) async {
    final db = DBHelper.instance;
    final fetchedAt = await db.dayFetchedAt(basis, month, day);
    final stale = fetchedAt == null ||
        DateTime.now().difference(fetchedAt) > dayTtl;
    if (!force && !stale) {
      return DayResult(await db.eventsOnDay(basis, month, day), fresh: false);
    }
    if (!isConfigured) {
      return DayResult(await db.eventsOnDay(basis, month, day),
          fresh: false, error: fetchedAt == null ? null : 'offline');
    }
    try {
      final events = <Map<String, dynamic>>[];
      String? cursor;
      var offset = 0;
      while (true) {
        final res = await _post({
          'op': 'today',
          'basis': basis.name,
          'month': month,
          'day': day,
          'limit': 500,
          'offset': offset,
        });
        cursor ??= res['cursor'] as String?;
        final page = (res['events'] as List).cast<Map>();
        events.addAll(page.map((e) => e.cast<String, dynamic>()));
        offset += page.length;
        if (page.isEmpty || offset >= (res['total'] as num).toInt()) break;
      }
      await db.replaceDay(basis, month, day, events);
      if (cursor != null) await _seedCursor(cursor);
      return DayResult(await db.eventsOnDay(basis, month, day), fresh: true);
    } catch (e) {
      return DayResult(await db.eventsOnDay(basis, month, day),
          fresh: false, error: '$e');
    }
  }

  /// A day or a refresh page can be a megabyte of JSON: decoding it on the
  /// UI thread stalls every animation. Large answers are decoded on a
  /// background isolate in release builds (tests run in debug, where a real
  /// isolate would not finish under the fake clock).
  static int backgroundDecodeOver = 32 * 1024;

  static Future<Map<String, dynamic>> decodeJsonBody(Uint8List bytes) async {
    if ((kReleaseMode || kProfileMode) && !kIsWeb && bytes.length > backgroundDecodeOver) {
      return compute(_decodeBody, bytes);
    }
    return _decodeBody(bytes);
  }

  static Map<String, dynamic> _decodeBody(Uint8List bytes) =>
      (jsonDecode(utf8.decode(bytes)) as Map).cast<String, dynamic>();

  /// The newest published events, newest first (op `latest`), a page at a
  /// time: pass the previous page's [LatestBatch.beforeId]. Online only; the
  /// events are cached so their pages and marks work later offline.
  Future<LatestBatch> loadLatest(
      {int? beforeId, int limit = 50, List<String>? categories, List<String>? sections}) async {
    final res = await _post({
      'op': 'latest',
      'limit': limit,
      if (beforeId != null) 'before_id': beforeId,
      if (categories != null && categories.isNotEmpty) 'categories': categories,
      if (sections != null && sections.isNotEmpty) 'sections': sections,
    });
    final raw = [for (final e in res['events'] as List) (e as Map).cast<String, dynamic>()];
    await DBHelper.instance.upsertEvents(raw);
    return LatestBatch([for (final e in raw) HistEvent.fromJson(e)],
        more: res['more'] == true, beforeId: (res['before_id'] as num?)?.toInt());
  }

  /// Events from the years a reader can have lived through (op `recent`:
  /// the server's "I was there" window), most relevant first. Online only;
  /// the events are cached so their pages and marks work later offline.
  Future<List<HistEvent>> loadRecent({int limit = 150, List<String>? sections}) async {
    final res = await _post({
      'op': 'recent',
      'limit': limit,
      if (sections != null && sections.isNotEmpty) 'sections': sections,
    });
    final raw = [for (final e in res['events'] as List) (e as Map).cast<String, dynamic>()];
    await DBHelper.instance.upsertEvents(raw);
    return [for (final e in raw) HistEvent.fromJson(e)];
  }

  /// One event, refreshed from the server when possible.
  Future<HistEvent?> loadEvent(int id) async {
    final cached = await DBHelper.instance.eventById(id);
    if (!isConfigured) return cached;
    try {
      final res = await _post({'op': 'event', 'id': id});
      final json = (res['event'] as Map).cast<String, dynamic>();
      await DBHelper.instance.upsertEvents([json]);
      return HistEvent.fromJson(json);
    } on ApiException catch (e) {
      if (e.status == 404) {
        await DBHelper.instance.deleteEvents([id]);
        return null;
      }
      return cached;
    } catch (_) {
      return cached;
    }
  }

  /// Apply server changes since the stored cursor to cached days. Does
  /// nothing before the first day has been loaded (no cursor yet).
  /// Returns the number of events written.
  Future<int> refresh() async {
    if (!isConfigured || _refreshing) return 0;
    _refreshing = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      var cursor = prefs.getString(_kCursorKey);
      if (cursor == null) return 0;
      var written = 0;
      Set<String>? days;
      for (var page = 0; page < 50; page++) {
        final res = await _post({'op': 'refresh', 'cursor': cursor, 'limit': 500});
        final events = [
          for (final e in (res['events'] as List)) (e as Map).cast<String, dynamic>(),
        ];
        final removed = [
          for (final r in (res['removed'] as List)) ((r as Map)['id'] as num).toInt(),
        ];
        final cached = await DBHelper.instance.cachedIds(events.map((e) => (e['id'] as num).toInt()));
        // One read of the fetched days, then checked in memory: a page is
        // 500 events and a boot can be 50 pages.
        days ??= await DBHelper.instance.fetchedDayKeys();
        final keep = [
          for (final e in events)
            if (cached.contains((e['id'] as num).toInt()) || DBHelper.dayKeysOf(e).any(days.contains)) e,
        ];
        await DBHelper.instance.upsertEvents(keep);
        await DBHelper.instance.deleteEvents(removed);
        written += keep.length;
        cursor = res['cursor'] as String;
        await prefs.setString(_kCursorKey, cursor);
        if (res['more'] != true) break;
      }
      return written;
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _seedCursor(String cursor) async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getString(_kCursorKey) == null) {
      await prefs.setString(_kCursorKey, cursor);
    }
  }

  /// Returns the signed-in user's token, or null. Set by [AuthService] so
  /// every op carries it (read ops widen to gated sections in Phase 8).
  String? Function() tokenProvider = () => null;

  /// One API op. Auth ops go through here too, so all HTTP stays in this
  /// class. Throws [ApiException] on a non-200 / `ok:false` answer.
  Future<Map<String, dynamic>> call(Map<String, Object?> body, {String? token}) =>
      _post(body, token: token);

  Future<Map<String, dynamic>> _post(Map<String, Object?> body, {String? token}) async {
    final t = token ?? tokenProvider();
    final headers = {'Content-Type': 'application/json', 'X-Api-Key': _key};
    if (t != null && t.isNotEmpty) {
      // msbhorizons strips Authorization before PHP; X-Auth-Token gets through.
      headers['Authorization'] = 'Bearer $t';
      headers['X-Auth-Token'] = t;
    }
    final res = await client
        .post(Uri.parse(apiUrl), headers: headers, body: jsonEncode(body))
        .timeout(_timeout);
    Map<String, dynamic>? json;
    try {
      json = await decodeJsonBody(res.bodyBytes);
    } catch (_) {
      json = null;
    }
    if (res.statusCode != 200 || json == null || json['ok'] != true) {
      throw ApiException(res.statusCode, json?['error'] as String? ?? 'http');
    }
    return json;
  }
}

class ApiException implements Exception {
  ApiException(this.status, this.error);
  final int status;
  final String error;

  @override
  String toString() => 'API $status: $error';
}
