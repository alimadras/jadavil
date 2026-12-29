import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/data/point_rules.dart';
import 'package:jadavil/pages/my_contributions.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/engagement_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/engage_sheets.dart' show formatEngageDate;

import 'event_model_test.dart' show loadTodayFixture;

void main() {
  final fixture = loadTodayFixture();
  final trenton = fixture.firstWhere((e) => (e['summary'] as String).contains('Trenton'));
  late List<Map<String, dynamic>> requests;
  bool offline = false;

  Map<String, Object?> item(int id, String kind, Map<String, Object?> f, {bool available = true, int points = 1}) => {
        'id': id,
        'kind': kind,
        'created_at': '2026-12-29T09:00:00Z',
        'points': points,
        'status': 'visible',
        ...f,
        'event': {
          'id': available ? trenton['id'] : 999,
          'title': available ? 'Battle of Trenton' : null,
          'year': available ? 1776 : null,
          'category': 'event',
          'available': available,
        },
      };

  http.Response ok(Map<String, Object?> b) => http.Response(jsonEncode({'ok': true, ...b}), 200,
      headers: {'content-type': 'application/json; charset=utf-8'});

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await CalendarService.instance.load();
    DBHelper.instance.useMemoryForTest();
    AuthService.instance.resetForTest();
    requests = [];
    offline = false;
    SyncService.instance.apiKeyOverride = 'test-key';
    SyncService.instance.client = MockClient((req) async {
      if (offline) throw http.ClientException('offline');
      final body = (jsonDecode(req.body) as Map).cast<String, dynamic>();
      requests.add(body);
      final user = {'id': 2, 'display_name': 'Plain', 'points': 42};
      switch (body['op']) {
        case 'authGoogle':
          return ok({'token': 'd' * 64, 'user': user});
        case 'me':
          return ok({'user': user});
        case 'engage':
          return ok({
            'results': [for (final i in body['items'] as List) {'client_id': (i as Map)['client_id'], 'ok': true, 'points': 1}],
            'user': user,
          });
        case 'myContributions':
          final all = [
            item(9, 'witness', {'testimony': 'I heard the guns'}, points: 10),
            item(8, 'alt_date', {
              'date': {'calendar': 'hijri', 'year': 1190, 'month': 11, 'day': 15, 'precision': 'day'},
              'source': {'title': 'Annals'},
            }, points: 10),
            item(7, 'verdict', {'value': false, 'source': {'title': 'Letters'}}, available: false, points: 5),
            item(6, 'translation', {'lang': 'ur', 'title': 'ٹرینٹن کی جنگ'}),
            item(5, 'relevance', {'score': 4}),
          ];
          final kind = body['kind'];
          final before = body['before_id'] as int?;
          final list = all
              .where((i) => kind == null || i['kind'] == kind)
              .where((i) => before == null || (i['id'] as int) < before)
              .toList();
          final page = list.take(3).toList();
          return ok({
            'items': page,
            'more': list.length > 3,
            'totals': {
              'comment': {'count': 0, 'points': 0, 'today': 20, 'cap': 20},
              'relevance': {'count': 1, 'points': 1, 'today': 1, 'cap': 50},
              'witness': {'count': 1, 'points': 10, 'today': 0, 'cap': 50},
            },
            'user': user,
          });
        case 'event':
          return ok({'event': trenton});
      }
      return http.Response(jsonEncode({'ok': false, 'error': 'op'}), 400);
    });
    AuthService.instance.googleIdTokenOverride = () async => 'g';
    await AuthService.instance.signInWithGoogle();
    // Finish the sign-in's background drain here, outside the widget test's
    // fake clock, or the page's own drain would wait on it forever.
    await EngagementService.instance.drain();
    requests.clear();
  });

  tearDown(() {
    SyncService.instance.apiKeyOverride = null;
    AuthService.instance.resetForTest();
  });

  test('descriptions and dates', () {
    expect(formatEngageDate({'calendar': 'hijri', 'year': 300, 'month': 7, 'day': 15, 'precision': 'day'}),
        contains('300 AH'));
    expect(formatEngageDate({'calendar': 'western', 'year': -43, 'precision': 'year'}), '44 BCE');
    expect(formatEngageDate({'calendar': 'western', 'year': 1500, 'precision': 'approximate'}), 'c. 1500');
    expect(describeContribution({'kind': 'relevance', 'score': 3}), 'Relevance 3 of 5');
    expect(describeContribution({'kind': 'verdict', 'value': true, 'source': {'title': 'B'}}),
        'Said it is true · source: B');
    expect(describeContribution({'kind': 'translation', 'lang': 'gu', 'title': 'x'}), 'Translated into Gujarati: x');
    expect(describeContribution({'kind': 'witness'}), 'You were there');
  });

  Widget app() => MaterialApp(theme: buildAppTheme(), home: const MyContributionsPage());

  testWidgets('history, totals, today caps, paging, filters, open event', (tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(requests.last, {'op': 'myContributions', 'limit': 50});
    expect(find.text('42 points'), findsOneWidget);
    expect(find.text(badgeFor(42).name), findsOneWidget);
    expect(find.textContaining('Comments 20 of 20 (limit reached)'), findsOneWidget);
    expect(find.textContaining('You were there: "I heard the guns"'), findsOneWidget);
    expect(find.text('Event no longer available'), findsOneWidget);
    expect(find.text('+10'), findsNWidgets(2));
    expect(find.text('Relevance 1'), findsOneWidget, reason: 'filter chip with count');

    await tester.tap(find.text('Older'));
    await tester.pumpAndSettle();
    expect(requests.last['before_id'], 7);
    expect(find.textContaining('Relevance 4 of 5'), findsOneWidget);
    expect(find.text('Older'), findsNothing);

    await tester.tap(find.text('Event no longer available'));
    await tester.pumpAndSettle();
    expect(find.text('That event is no longer available.'), findsOneWidget);

    await tester.tap(find.textContaining('Battle of Trenton').first);
    await tester.pumpAndSettle();
    expect(find.text('Your take'.toUpperCase()), findsOneWidget, reason: 'event page opened');
    Navigator.of(tester.element(find.text('YOUR TAKE'))).pop();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('filter_translation')));
    await tester.pumpAndSettle();
    expect(requests.last['kind'], 'translation');
    expect(find.textContaining('Translated into Urdu'), findsOneWidget);
    expect(find.textContaining('I heard the guns'), findsNothing);
  });

  testWidgets('queued engagements show and are sent first', (tester) async {
    offline = true;
    await EngagementService.instance.submit(trenton['id'] as int, EngageKind.relevance, {'score': 2});
    expect(EngagementService.instance.pending.value, 1);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(find.text('1 waiting to send'), findsOneWidget);
    expect(find.text("Couldn't load your contributions."), findsOneWidget);

    offline = false;
    await tester.tap(find.text('Send now'));
    await tester.pumpAndSettle();
    expect(requests.map((r) => r['op']), containsAllInOrder(['engage', 'myContributions']));
    expect(find.byKey(const ValueKey('pending')), findsNothing);
  });
}
