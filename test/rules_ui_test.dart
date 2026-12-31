import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/models/event.dart';
import 'package:jadavil/pages/event_detail.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/engagement_service.dart';
import 'package:jadavil/services/reading_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/event_card.dart';

import 'event_model_test.dart' show loadTodayFixture;

void main() {
  final base = loadTodayFixture().firstWhere((e) => (e['summary'] as String).contains('Trenton'));
  final promoted = {
    ...base,
    'status': 'disputed',
    'translations': {
      'ur': {'title': 'ٹرینٹن کی جنگ', 'summary': 'واشنگٹن نے دریا پار کیا۔'},
    },
    'alt_dates': [
      {
        'date': {'calendar': 'western', 'year': 1776, 'month': 12, 'day': 25, 'precision': 'day'},
        'sources': [
          {'title': 'Chronicle A'},
          {'title': 'Chronicle B'},
        ],
        'support': 3.4,
      },
    ],
  };
  late List<Map<String, dynamic>> requests;
  late bool voted;
  late Map<String, dynamic> served; // what the page gets when it re-fetches

  http.Response ok(Map<String, Object?> b) => http.Response(jsonEncode({'ok': true, ...b}), 200,
      headers: {'content-type': 'application/json; charset=utf-8'});

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await CalendarService.instance.load();
    await ReadingService.instance.load();
    DBHelper.instance.useMemoryForTest();
    AuthService.instance.resetForTest();
    requests = [];
    voted = false;
    served = promoted;
    SyncService.instance.apiKeyOverride = 'test-key';
    SyncService.instance.client = MockClient((req) async {
      final body = (jsonDecode(req.body) as Map).cast<String, dynamic>();
      requests.add(body);
      final user = {'id': 2, 'display_name': 'Plain', 'points': 3};
      switch (body['op']) {
        case 'authGoogle':
          return ok({'token': 'e' * 64, 'user': user});
        case 'me':
          return ok({'user': user});
        case 'event':
          return ok({'event': served});
        case 'myEngagements':
          return ok({'items': []});
        case 'discussion':
          return ok({
            'items': [
              {'id': 70, 'kind': 'comment', 'text': 'buy pills', 'author': 'Spammer', 'mine': false,
               'created_at': '2026-12-29T08:00:00Z'},
              {'id': 71, 'kind': 'comment', 'text': 'my note', 'author': 'Plain', 'mine': true,
               'created_at': '2026-12-29T08:00:00Z'},
            ],
            'more': false,
          });
        case 'proposals':
          return ok({
            'translations': [
              {'id': 50, 'lang': 'gu', 'title': 'ટ્રેન્ટનનું યુદ્ધ', 'author': 'Fatema S.', 'mine': false,
               'my_vote': voted, 'support': voted ? 2.3 : 1.0, 'needed': 2.0, 'shown': voted},
              {'id': 51, 'lang': 'ur', 'title': 'میرا ترجمہ', 'author': 'Plain', 'mine': true,
               'my_vote': null, 'support': 0, 'needed': 2.0, 'shown': false},
            ],
            'alt_dates': [],
          });
        case 'vote':
          voted = body['value'] == true;
          return ok({'points': 1, 'status': 'disputed', 'user': {...user, 'points': 4}});
        case 'flag':
          return ok({'hidden': false});
      }
      return http.Response(jsonEncode({'ok': false, 'error': 'op'}), 400);
    });
  });

  tearDown(() {
    SyncService.instance.apiKeyOverride = null;
    AuthService.instance.resetForTest();
  });

  test('payload round-trips translations and other dates', () {
    final e = HistEvent.fromJson(promoted);
    expect(e.translationIn('ur')!.title, 'ٹرینٹن کی جنگ');
    expect(e.translationIn('gu'), isNull);
    expect(e.translationIn(null), isNull);
    expect(e.altDates.single.sources.length, 2);
    final again = HistEvent.fromJson(jsonDecode(jsonEncode(e.toJson())) as Map<String, dynamic>);
    expect(again.translations['ur']!.summary, 'واشنگٹن نے دریا پار کیا۔');
    expect(again.altDates.single.support, 3.4);
  });

  testWidgets('card follows the reading language', (tester) async {
    final e = HistEvent.fromJson(promoted);
    await tester.pumpWidget(MaterialApp(theme: buildAppTheme(), home: Scaffold(body: EventCard(event: e))));
    expect(find.text('ٹرینٹن کی جنگ'), findsNothing);
    await ReadingService.instance.setLang('ur');
    await tester.pump();
    expect(find.text('ٹرینٹن کی جنگ'), findsOneWidget);
    await ReadingService.instance.setLang('fr');
    await tester.pump();
    expect(find.text('ٹرینٹن کی جنگ'), findsNothing, reason: 'no French translation: the original');
    await ReadingService.instance.setLang(null);
  });

  testWidgets('event page: a seeded translation says it is machine-made', (tester) async {
    final j = jsonDecode(jsonEncode(promoted)) as Map<String, dynamic>;
    j['translations'] = {
      'en': {'title': 'Battle in English', 'summary': null, 'seeded': true},
    };
    served = j;
    final e = HistEvent.fromJson(j);
    expect(HistEvent.fromJson(e.toJson()).translationIn('en')!.seeded, isTrue);
    await ReadingService.instance.setLang('en');
    await tester.pumpWidget(MaterialApp(theme: buildAppTheme(), home: EventDetailPage(event: e)));
    await tester.pumpAndSettle();
    expect(find.text('Battle in English'), findsOneWidget);
    expect(find.text('Machine translation · show the original'), findsOneWidget);
    await ReadingService.instance.setLang(null);
  });

  testWidgets('event page: translation toggle, also dated, agree, report', (tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    AuthService.instance.googleIdTokenOverride = () async => 'g';
    await AuthService.instance.signInWithGoogle();
    await EngagementService.instance.drain();
    await ReadingService.instance.setLang('ur');

    await tester.pumpWidget(
        MaterialApp(theme: buildAppTheme(), home: EventDetailPage(event: HistEvent.fromJson(promoted))));
    await tester.pumpAndSettle();
    expect(find.text('ٹرینٹن کی جنگ'), findsOneWidget);
    expect(find.text('واشنگٹن نے دریا پار کیا۔'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('toggle_original')));
    await tester.pumpAndSettle();
    expect(find.text('ٹرینٹن کی جنگ'), findsNothing);
    expect(find.text('Show the Urdu translation'), findsOneWidget);

    expect(find.byKey(const ValueKey('alt_dates')), findsOneWidget);
    expect(find.textContaining('25 December 1776 · Chronicle A, Chronicle B'), findsOneWidget);

    // Proposals: someone else's has Agree, mine does not.
    expect(find.byKey(const ValueKey('agree_50')), findsOneWidget);
    expect(find.byKey(const ValueKey('agree_51')), findsNothing);
    final before = requests.where((r) => r['op'] == 'event').length;
    await tester.tap(find.byKey(const ValueKey('agree_50')));
    await tester.pumpAndSettle();
    expect(requests.firstWhere((r) => r['op'] == 'vote'), {'op': 'vote', 'engagement_id': 50, 'value': true});
    expect(find.text('Agreed · +1 point'), findsOneWidget);
    expect(find.text('Agreed'), findsOneWidget);
    expect(find.textContaining('· on the card'), findsOneWidget);
    expect(requests.where((r) => r['op'] == 'event').length, before + 1, reason: 'page re-fetched the event');
    expect(AuthService.instance.user!.points, 4);

    // Report: not offered on your own comment.
    expect(find.byKey(const ValueKey('flag_71')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('flag_70')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('flag_spam')));
    await tester.pumpAndSettle();
    expect(requests.last, {'op': 'flag', 'engagement_id': 70, 'reason': 'spam'});
    expect(find.text('Reported. Thank you.'), findsOneWidget);
    await ReadingService.instance.setLang(null);
  });
}
