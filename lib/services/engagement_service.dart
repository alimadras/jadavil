import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'package:jadavil/data/point_rules.dart';
import 'package:jadavil/models/event.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/sync_service.dart';

/// What [EngagementService.submit] tells the page.
class EngageOutcome {
  const EngageOutcome({required this.estimatedPoints, required this.sent, this.error});

  /// The optimistic "+N" (the server's award may be lower: daily caps).
  final int estimatedPoints;

  /// False while it waits in the queue (offline, or the server is down).
  final bool sent;

  /// The server refused it (e.g. `limit`, `same_date`), already dropped.
  final String? error;
}

/// Local-first engagements. Every action is written to `mine` (so the page
/// shows it at once) and queued in `outbox`, then [drain] sends the queue
/// as `engage` batches. Queue rows go only once the server has answered for
/// them; a network failure leaves them for the next drain (app paused, sign
/// in, boot, the next action). Points come from the server: each answer
/// carries the user row, which goes straight to [AuthService].
class EngagementService {
  EngagementService._();
  static final EngagementService instance = EngagementService._();

  /// Engagements waiting to be sent.
  final ValueNotifier<int> pending = ValueNotifier<int>(0);

  bool _draining = false;
  final _rand = Random.secure();

  String _newClientId() {
    final b = List<int>.generate(12, (_) => _rand.nextInt(256));
    final hex = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    return '${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}-$hex';
  }

  /// The local key of an engagement: one per relevance / verdict / witness
  /// per event, one translation per language, one correction per field, one
  /// story link per other event, and every comment and alternate date on
  /// its own. Mirrors the server's ukey, so an offline edit replaces the
  /// queued one.
  static String okey(int eventId, EngageKind kind, {String? lang, String? clientId, String? field, int? target}) {
    switch (kind) {
      case EngageKind.relevance:
      case EngageKind.verdict:
      case EngageKind.witness:
        return '$eventId:${kind.wire}:';
      case EngageKind.translation:
        return '$eventId:translation:$lang';
      case EngageKind.correction:
        return '$eventId:correction:$field';
      case EngageKind.link:
        return '$eventId:link:e$target';
      case EngageKind.comment:
      case EngageKind.altDate:
        return '$eventId:${kind.wire}:$clientId';
    }
  }

  /// The local key part of a correction, as the server's ukey: the field,
  /// or for a person (several per event) `person:<id>` when picked from the
  /// search, `person:n:<name>` (lower case, single spaces) when new.
  static String? correctionKey(Map<String, Object?> fields) {
    final field = fields['field'] as String?;
    if (field != 'person') return field;
    final p = (fields['person'] as Map?) ?? const {};
    final id = (p['id'] as num?)?.toInt();
    if (id != null) return 'person:$id';
    final name = ((p['name'] as String?) ?? '').trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    return 'person:n:${name.length > 55 ? name.substring(0, 55) : name}';
  }

  /// Whether "I was there" is offered for [e] (server rule: same).
  static bool witnessAllowed(HistEvent e, {DateTime? now}) {
    final y = e.date.year;
    if (e.category == EventCategory.observance || e.date.recurring || y == null) return false;
    return y >= (now ?? DateTime.now().toUtc()).year - kWitnessYears;
  }

  static bool _hasBonus(EngageKind kind, Map<String, Object?> item) {
    switch (kind) {
      case EngageKind.verdict:
        return item['source'] != null;
      case EngageKind.witness:
        final t = item['testimony'];
        return t is String && t.trim().isNotEmpty;
      default:
        return false;
    }
  }

  /// Record an engagement and try to send it. [fields] are the kind's own
  /// fields (`score`, `value` + `source`, `date` + `source` + `note`,
  /// `lang` + `title` + `summary`, `text`, `testimony`).
  Future<EngageOutcome> submit(int eventId, EngageKind kind, Map<String, Object?> fields) async {
    if (!AuthService.instance.signedIn) {
      throw StateError('Sign in to take part');
    }
    final clientId = _newClientId();
    final key = okey(eventId, kind,
        lang: fields['lang'] as String?,
        clientId: clientId,
        field: kind == EngageKind.correction ? correctionKey(fields) : fields['field'] as String?,
        target: (fields['target_id'] as num?)?.toInt());
    final item = <String, Object?>{
      'client_id': clientId,
      'event_id': eventId,
      'kind': kind.wire,
      ...fields,
    };
    final prev = (await DBHelper.instance.mine(eventId))[key];
    // Fixing your own proposal in place (`replaces`) earns nothing new.
    var estimate = prev == null && fields['replaces'] == null ? kind.rule.base : 0;
    final bonusNow = _hasBonus(kind, item);
    if (bonusNow && !(prev?['bonus'] == true)) estimate += kind.rule.bonus;
    await DBHelper.instance.putMine(eventId, key, {
      ...item,
      'pending': true,
      'bonus': bonusNow || prev?['bonus'] == true,
      'points': ((prev?['points'] as num?)?.toInt() ?? 0) + estimate,
      'created_at': DateTime.now().toUtc().toIso8601String(),
    });
    await DBHelper.instance.enqueue(key, clientId, eventId, item);
    pending.value = await DBHelper.instance.outboxCount();
    final errors = await drain();
    final queued = (await DBHelper.instance.queuedKeys(eventId)).contains(key);
    return EngageOutcome(
      estimatedPoints: errors.containsKey(clientId) ? 0 : estimate,
      sent: !queued,
      error: errors[clientId],
    );
  }

  Future<void>? _inflight;
  Map<String, String> _lastErrors = const {};

  /// Send the queue. Returns item errors by client id (those items are
  /// dropped: retrying would fail the same way). Safe to call any time.
  Future<Map<String, String>> drain() async {
    if (_draining) {
      await _inflight;
      return _lastErrors;
    }
    if (!AuthService.instance.signedIn || !SyncService.instance.isConfigured) return const {};
    _draining = true;
    final done = Completer<void>();
    _inflight = done.future;
    final errors = <String, String>{};
    final retouch = <int>{};
    try {
      while (true) {
        final batch = await DBHelper.instance.outbox(limit: 50);
        if (batch.isEmpty) break;
        Map<String, dynamic> body;
        try {
          body = await SyncService.instance.call({
            'op': 'engage',
            'items': [for (final b in batch) b.item],
          });
        } on ApiException catch (e) {
          if (e.status == 401) {
            unawaited(AuthService.instance.refreshUser());
          } else if (e.status == 400) {
            // The batch itself is malformed: it can never succeed.
            await DBHelper.instance.dequeue([for (final b in batch) (okey: b.okey, clientId: b.clientId)]);
            continue;
          }
          break;
        } catch (_) {
          break; // offline: keep the queue
        }
        final results = (body['results'] as List? ?? const []).cast<Map>();
        final answered = <({String okey, String clientId})>[];
        for (var i = 0; i < batch.length && i < results.length; i++) {
          final b = batch[i];
          final r = results[i].cast<String, dynamic>();
          answered.add((okey: b.okey, clientId: b.clientId));
          final eventId = (b.item['event_id'] as num).toInt();
          if (r['ok'] == true) {
            final mine = (await DBHelper.instance.mine(eventId))[b.okey];
            if (mine != null && mine['client_id'] == b.clientId) {
              await DBHelper.instance.putMine(eventId, b.okey, {...mine, 'pending': false});
            }
          } else {
            errors[b.clientId] = r['error'] as String? ?? 'error';
            retouch.add(eventId);
          }
        }
        await DBHelper.instance.dequeue(answered);
        if (body['user'] is Map) {
          await AuthService.instance.applyServerUser(body['user']);
        }
        if (results.length < batch.length) break; // unexpected answer: try later
      }
      // Undo refused optimistic rows from the server's view.
      for (final id in retouch) {
        await loadMine(id);
      }
    } finally {
      pending.value = await DBHelper.instance.outboxCount();
      _lastErrors = errors;
      _draining = false;
      done.complete();
    }
    return errors;
  }

  /// The reader's engagements on [eventId]: refreshed from the server when
  /// possible, keeping anything still queued here.
  Future<Map<String, Map<String, dynamic>>> loadMine(int eventId) async {
    if (AuthService.instance.signedIn && SyncService.instance.isConfigured) {
      try {
        final body = await SyncService.instance.call({'op': 'myEngagements', 'event_id': eventId});
        final rows = <String, Map<String, Object?>>{};
        for (final raw in (body['items'] as List? ?? const [])) {
          final m = (raw as Map).cast<String, Object?>();
          final kind = EngageKind.parse(m['kind'] as String?);
          if (kind == null) continue;
          final key = okey(eventId, kind,
              lang: m['lang'] as String?,
              clientId: kind == EngageKind.comment ? m['client_id'] as String? : '${m['id']}',
              field: m['ukey'] as String? ?? m['field'] as String?,
              target: (m['target_id'] as num?)?.toInt());
          rows[key] = {
            ...m,
            'event_id': eventId,
            'pending': false,
            'bonus': _hasBonus(kind, m),
          };
        }
        await DBHelper.instance.replaceMine(eventId, rows, await DBHelper.instance.queuedKeys(eventId));
      } catch (_) {}
    }
    return DBHelper.instance.mine(eventId);
  }

  /// Public comments and testimonies, newest first.
  Future<({List<Map<String, dynamic>> items, bool more})> discussion(int eventId, {int? beforeId}) async {
    final body = await SyncService.instance.call({
      'op': 'discussion',
      'event_id': eventId,
      'limit': 30,
      if (beforeId != null) 'before_id': beforeId,
    });
    return (
      items: [for (final i in (body['items'] as List? ?? const [])) (i as Map).cast<String, dynamic>()],
      more: body['more'] == true,
    );
  }

  /// The reader's history (newest first), totals per kind and today's
  /// points against each daily cap. The answer's user row refreshes points.
  Future<Map<String, dynamic>> contributions({EngageKind? kind, int? beforeId}) async {
    final body = await SyncService.instance.call({
      'op': 'myContributions',
      'limit': 50,
      if (kind != null) 'kind': kind.wire,
      if (beforeId != null) 'before_id': beforeId,
    });
    if (body['user'] is Map) await AuthService.instance.applyServerUser(body['user']);
    return body;
  }

  /// Everyone's translations, corrections and story links on an event, with support.
  Future<Map<String, dynamic>> proposals(int eventId) =>
      SyncService.instance.call({'op': 'proposals', 'event_id': eventId});

  /// Agree with (or withdraw from) a translation, correction or story link. Online
  /// only: a vote is cheap to redo, so it is not queued.
  Future<int> vote(int engagementId, bool value) async {
    final b = await SyncService.instance.call({'op': 'vote', 'engagement_id': engagementId, 'value': value});
    if (b['user'] is Map) await AuthService.instance.applyServerUser(b['user']);
    return (b['points'] as num?)?.toInt() ?? 0;
  }

  /// Take back your own correction or story link while it is not in force
  /// (op `withdraw`; 409 `applied` once it is). The points it earned go
  /// too. Online only; refreshes this event's local rows.
  Future<int> withdraw(int eventId, int engagementId) async {
    final b = await SyncService.instance.call({'op': 'withdraw', 'engagement_id': engagementId});
    if (b['user'] is Map) await AuthService.instance.applyServerUser(b['user']);
    await loadMine(eventId);
    return (b['points'] as num?)?.toInt() ?? 0;
  }

  /// Report a comment or testimony. Returns whether it is now hidden.
  Future<bool> flag(int engagementId, String reason) async {
    final b = await SyncService.instance.call({'op': 'flag', 'engagement_id': engagementId, 'reason': reason});
    return b['hidden'] == true;
  }

  /// Sign-out: send what can be sent, then forget this reader's state.
  Future<void> forgetReader() async {
    await drain();
    await DBHelper.instance.clearEngagements();
    pending.value = 0;
  }
}
