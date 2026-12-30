import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/data/point_rules.dart';
import 'package:jadavil/models/event.dart';
import 'package:jadavil/pages/event_detail.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/engagement_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';

import 'event_model_test.dart' show loadTodayFixture;

/// A tiny stand-in for the engagement ops: same keys and point rules as
/// `_jadavil_engage.php` (minus daily caps).
class FakeServer {
  final rows = <String, Map<String, dynamic>>{};
  final awarded = <String>{};
  final discussion = <Map<String, dynamic>>[];
  final requests = <Map<String, dynamic>>[];
  int points = 0;
  bool offline = false;
  String? refuseKind; // answer this kind with an item error
  int _id = 100;

  Map<String, Object?> user() => {
        'id': 2, 'email': 'r@example.com', 'display_name': 'Reader', 'alias': null,
        'has_google': true, 'has_apple': false, 'points': points, 'rank': 1,
        'leaderboard_visible': true, 'fatimid_access': 'none',
      };

  http.Response _ok(Map<String, Object?> b) => http.Response(jsonEncode({'ok': true, ...b}), 200,
      headers: {'content-type': 'application/json; charset=utf-8'});

  String _ukey(Map<String, dynamic> it) => switch (it['kind']) {
        'translation' => it['lang'] as String,
        'comment' => it['client_id'] as String,
        'alt_date' => jsonEncode(it['date']),
        'correction' => it['field'] as String,
        _ => '',
      };

  int _award(String key, String reason, int p) => awarded.add('$key/$reason') ? p : 0;

  Future<http.Response> handle(http.Request req) async {
    if (offline) throw http.ClientException('offline');
    final body = (jsonDecode(req.body) as Map).cast<String, dynamic>();
    requests.add(body);
    switch (body['op']) {
      case 'authGoogle':
        return _ok({'token': 'b' * 64, 'user': user()});
      case 'me':
        return _ok({'user': user()});
      case 'engage':
        final results = [];
        for (final raw in body['items'] as List) {
          final it = (raw as Map).cast<String, dynamic>();
          if (it['kind'] == refuseKind) {
            results.add({'client_id': it['client_id'], 'ok': false, 'error': 'limit'});
            continue;
          }
          final key = '${it['event_id']}:${it['kind']}:${_ukey(it)}';
          final rule = EngageKind.parse(it['kind'] as String)!.rule;
          final prev = rows[key];
          rows[key] = {...it, 'id': prev?['id'] ?? _id++};
          var p = _award(key, 'base', rule.base);
          final bonus = (it['kind'] == 'verdict' && it['source'] != null) ||
              (it['kind'] == 'witness' && it['testimony'] != null);
          if (bonus) p += _award(key, 'bonus', rule.bonus);
          points += p;
          if (it['kind'] == 'comment') {
            discussion.insert(0, {'id': rows[key]!['id'], 'kind': 'comment', 'text': it['text'],
                'author': 'Reader', 'created_at': '2026-12-29T10:00:00Z'});
          }
          results.add({'client_id': it['client_id'], 'ok': true, 'points': p});
        }
        return _ok({'results': results, 'points_awarded': 0, 'user': user()});
      case 'myEngagements':
        return _ok({
          'items': [
            for (final e in rows.entries)
              if (e.value['event_id'] == body['event_id'])
                {
                  ...e.value,
                  if (e.value['kind'] == 'relevance') 'score': e.value['score'],
                  if (e.value['kind'] == 'verdict') 'value': e.value['value'],
                  'points': 1,
                },
          ],
        });
      case 'discussion':
        return _ok({'items': discussion, 'more': false});
      case 'event':
        return http.Response(jsonEncode({'ok': false, 'error': 'not_found'}), 404);
      case 'signOut':
        return _ok({});
    }
    return http.Response(jsonEncode({'ok': false, 'error': 'op'}), 400);
  }
}

void main() {
  final fixture = loadTodayFixture();
  final events = fixture.map(HistEvent.fromJson).toList();
  HistEvent recent() => events.firstWhere((e) => (e.date.year ?? 0) >= 2000 && e.category == EventCategory.event);
  HistEvent old() => events.firstWhere((e) => e.summary.contains('Trenton'));
  late FakeServer server;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await CalendarService.instance.load();
    DBHelper.instance.useMemoryForTest();
    AuthService.instance.resetForTest();
    server = FakeServer();
    SyncService.instance.apiKeyOverride = 'test-key';
    SyncService.instance.client = MockClient(server.handle);
    AuthService.instance.googleIdTokenOverride = () async => 'g';
  });

  tearDown(() {
    SyncService.instance.apiKeyOverride = null;
    AuthService.instance.resetForTest();
  });

  Future<void> signIn() async {
    await AuthService.instance.signInWithGoogle();
    await EngagementService.instance.drain();
    server.requests.clear();
  }

  test('signed out readers cannot engage', () async {
    expect(() => EngagementService.instance.submit(1, EngageKind.relevance, {'score': 3}),
        throwsStateError);
  });

  test('submit sends at once, stores mine, takes points from the server', () async {
    await signIn();
    final id = old().id;
    final r = await EngagementService.instance.submit(id, EngageKind.relevance, {'score': 4});
    expect((r.sent, r.estimatedPoints, r.error), (true, 1, null));
    final sent = server.requests.single;
    expect(sent['op'], 'engage');
    expect((sent['items'] as List).single, containsPair('score', 4));
    expect(AuthService.instance.user!.points, 1);
    final mine = await DBHelper.instance.mine(id);
    expect(mine['$id:relevance:']!['score'], 4);
    expect(mine['$id:relevance:']!['pending'], false);
    // Changing the mark estimates no new points.
    final again = await EngagementService.instance.submit(id, EngageKind.relevance, {'score': 2});
    expect(again.estimatedPoints, 0);
    // A verdict with a source estimates base + bonus.
    final v = await EngagementService.instance.submit(
        id, EngageKind.verdict, {'value': true, 'source': {'title': 'Book'}});
    expect(v.estimatedPoints, 5);
    expect(AuthService.instance.user!.points, 6);
  });

  test('offline: queued, edits coalesce, sent once back online', () async {
    await signIn();
    final id = old().id;
    server.offline = true;
    final r1 = await EngagementService.instance.submit(id, EngageKind.relevance, {'score': 1});
    final r2 = await EngagementService.instance.submit(id, EngageKind.relevance, {'score': 5});
    await EngagementService.instance.submit(id, EngageKind.comment, {'text': 'Hello'});
    expect((r1.sent, r2.sent), (false, false));
    expect(EngagementService.instance.pending.value, 2, reason: 'relevance edits share one queue row');
    expect((await DBHelper.instance.mine(id))['$id:relevance:']!['pending'], true);

    server.offline = false;
    await EngagementService.instance.drain();
    expect(EngagementService.instance.pending.value, 0);
    final items = server.requests.where((q) => q['op'] == 'engage').expand((q) => q['items'] as List).toList();
    expect(items.length, 2);
    expect(items.firstWhere((i) => i['kind'] == 'relevance')['score'], 5);
    expect(server.points, 1 + 2);
  });

  test('a refused item is dropped and its optimistic row undone', () async {
    await signIn();
    final id = old().id;
    server.refuseKind = 'alt_date';
    final r = await EngagementService.instance.submit(id, EngageKind.altDate, {
      'date': {'calendar': 'western', 'year': 1777, 'precision': 'year'},
      'source': {'title': 'Letters'},
    });
    expect((r.error, r.estimatedPoints, r.sent), ('limit', 0, true));
    expect(EngagementService.instance.pending.value, 0);
    final mine = await DBHelper.instance.mine(id);
    expect(mine.keys.where((k) => k.contains('alt_date')), isEmpty);
  });

  test('sign out sends the queue, then forgets this reader', () async {
    await signIn();
    final id = old().id;
    server.offline = true;
    await EngagementService.instance.submit(id, EngageKind.relevance, {'score': 3});
    server.offline = false;
    await AuthService.instance.signOut();
    expect(server.rows.keys, contains('$id:relevance:'));
    expect(await DBHelper.instance.mine(id), isEmpty);
    expect(await DBHelper.instance.outboxCount(), 0);
  });

  test('"I was there" only for recent events', () {
    expect(EngagementService.witnessAllowed(recent(), now: DateTime.utc(2026)), isTrue);
    expect(EngagementService.witnessAllowed(old(), now: DateTime.utc(2026)), isFalse);
    expect(EngagementService.witnessAllowed(recent(), now: DateTime.utc(2200)), isFalse);
  });

  Widget page(HistEvent e) => MaterialApp(theme: buildAppTheme(), home: EventDetailPage(event: e));

  Future<void> scrollTo(WidgetTester tester, Finder f) async {
    await tester.scrollUntilVisible(f, 200, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
  }

  testWidgets('event page: relevance, correction with source, comment', (tester) async {
    await signIn();
    final e = old();
    await tester.pumpWidget(page(e));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('witness')), findsNothing, reason: '1776 is not recent');

    await scrollTo(tester, find.byKey(const ValueKey('relevance_4')));
    await tester.tap(find.byKey(const ValueKey('relevance_4')));
    await tester.pumpAndSettle();
    expect(find.text('Relevance saved · +1 points'), findsOneWidget);
    expect(find.byIcon(Icons.star_rounded), findsNWidgets(4));

    expect(find.byKey(const ValueKey('add_place')), findsNothing, reason: 'it has a place');
    await scrollTo(tester, find.byKey(const ValueKey('correct')));
    await tester.tap(find.byKey(const ValueKey('correct')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('corr_title')), 'Battle of Trenton');
    await tester.enterText(find.byKey(const ValueKey('source_url')), 'not a link');
    await tester.ensureVisible(find.byKey(const ValueKey('corr_save')));
    await tester.tap(find.byKey(const ValueKey('corr_save')));
    await tester.pumpAndSettle();
    expect(find.text('Use a full http(s) link'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('source_title')), 'Washington’s letters');
    await tester.enterText(find.byKey(const ValueKey('source_url')), 'https://example.org/l');
    await tester.ensureVisible(find.byKey(const ValueKey('corr_save')));
    await tester.tap(find.byKey(const ValueKey('corr_save')));
    await tester.pumpAndSettle();
    final corr = (server.requests.lastWhere((q) => q['op'] == 'engage')['items'] as List).single as Map;
    expect((corr['kind'], corr['field'], corr['title']), ('correction', 'title', 'Battle of Trenton'));
    expect(corr['source'], {'title': 'Washington’s letters', 'url': 'https://example.org/l'});
    expect(find.text('Correction saved · +5 points'), findsOneWidget);

    await scrollTo(tester, find.byKey(const ValueKey('comment')));
    await tester.enterText(find.byKey(const ValueKey('comment')), 'My great-grandfather crossed with him.');
    await tester.tap(find.byKey(const ValueKey('comment_send')));
    await tester.pumpAndSettle();
    expect(find.text('My great-grandfather crossed with him.'), findsOneWidget,
        reason: 'shown in the discussion, and the field is cleared');
    expect(AuthService.instance.user!.points, 8);
  });

  testWidgets('event page asks a signed-out reader to sign in', (tester) async {
    await tester.pumpWidget(page(recent()));
    await tester.pumpAndSettle();
    await scrollTo(tester, find.byKey(const ValueKey('witness')));
    await tester.tap(find.byKey(const ValueKey('relevance_3')));
    await tester.pumpAndSettle();
    expect(find.text('Continue with Google'), findsOneWidget);
    await tester.tap(find.text('Continue with Google'));
    await tester.pumpAndSettle();
    // Signed in, back on the page, and the mark went through.
    expect(AuthService.instance.signedIn, isTrue);
    expect(server.rows.keys, contains('${recent().id}:relevance:'));
  });
}
