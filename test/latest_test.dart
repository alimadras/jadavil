import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/pages/event_detail.dart';
import 'package:jadavil/pages/latest.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/engagement_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/engage_sheets.dart' show kTranslationLanguages, textDirectionFor;

import 'event_model_test.dart' show loadTodayFixture;

void main() {
  final fixture = loadTodayFixture();
  // 60 "new" entries, newest (highest id) first.
  final all = [
    for (var i = 0; i < 60; i++) {...fixture[i % fixture.length], 'id': 5000 - i, 'title': 'New entry $i'},
  ];
  late List<Map<String, dynamic>> requests;
  final recentBase = fixture.firstWhere((e) => e['id'] == 7); // 2004
  final oldBase = fixture.firstWhere((e) => e['id'] == 37); // 1776

  http.Response ok(Map<String, Object?> b) => http.Response(jsonEncode({'ok': true, ...b}), 200,
      headers: {'content-type': 'application/json; charset=utf-8'});

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await CalendarService.instance.load();
    DBHelper.instance.useMemoryForTest();
    AuthService.instance.resetForTest();
    requests = [];
    SyncService.instance.apiKeyOverride = 'test-key';
    SyncService.instance.client = MockClient((req) async {
      final b = (jsonDecode(req.body) as Map).cast<String, dynamic>();
      requests.add(b);
      switch (b['op']) {
        case 'authGoogle':
          return ok({'token': 'e' * 64, 'user': {'id': 2, 'display_name': 'Plain', 'points': 0}});
        case 'me':
          return ok({'user': {'id': 2, 'display_name': 'Plain', 'points': 0}});
        case 'latest':
          final before = b['before_id'] as int?;
          final rest = [for (final e in all) if (before == null || (e['id'] as int) < before) e];
          final page = rest.take(b['limit'] as int).toList();
          final more = rest.length > page.length;
          return ok({'events': page, 'more': more, 'before_id': more ? page.last['id'] : null});
        case 'event':
          return http.Response(jsonEncode({'ok': false, 'error': 'not_found'}), 404);
        case 'myEngagements':
          return ok({'items': []});
        case 'discussion':
          return ok({'items': [], 'more': false});
        case 'proposals':
          return ok({'translations': [], 'corrections': [], 'links': []});
        case 'chronology':
          return ok({'threads': []});
        case 'recent':
          return ok({
            'events': [
              for (var i = 0; i < 3; i++) {...recentBase, 'id': 7000 + i, 'title': 'Recent $i'},
              {...oldBase, 'id': 7100, 'title': 'Too old to have seen'},
            ],
            'from_year': 1926,
          });
        case 'engage':
          return ok({
            'results': [
              for (final it in b['items'] as List) {'client_id': (it as Map)['client_id'], 'ok': true, 'points': 1},
            ],
            'points_awarded': 1,
            'user': {'id': 2, 'display_name': 'Plain', 'points': 1},
          });
      }
      return http.Response(jsonEncode({'ok': false, 'error': 'op'}), 400);
    });
    AuthService.instance.googleIdTokenOverride = () async => 'g';
    await AuthService.instance.signInWithGoogle();
    await EngagementService.instance.drain();
  });

  tearDown(() {
    SyncService.instance.apiKeyOverride = null;
    AuthService.instance.resetForTest();
  });

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: buildAppTheme(), home: const LatestPage()));
    await tester.pumpAndSettle();
  }

  testWidgets('newest first; marking moves on; more pages load near the end', (tester) async {
    await pump(tester);
    expect(find.byKey(const ValueKey('latest_card_5000')), findsOneWidget, reason: 'the newest entry first');
    expect(find.text('0 of 50+ marked'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mark_relevant_5000')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('latest_card_4999')), findsOneWidget, reason: 'next card after a mark');
    expect(find.text('1 of 50+ marked'), findsOneWidget);

    final deck = tester.widget<PageView>(find.byKey(const ValueKey('latest_deck')));
    deck.controller!.jumpToPage(46);
    await tester.pumpAndSettle();
    expect(requests.where((r) => r['op'] == 'latest').length, 2, reason: 'the second page was fetched');
    expect(requests.lastWhere((r) => r['op'] == 'latest')['before_id'], 4951);
    expect(find.text('1 of 60 marked'), findsOneWidget, reason: 'all 60 loaded, no more');
  });

  testWidgets('recent and relevant: under the deck, each with I was there', (tester) async {
    await pump(tester);
    expect(requests.where((r) => r['op'] == 'recent').length, 1);
    expect(find.text('RECENT AND RELEVANT TO YOU'), findsOneWidget);
    expect(find.byKey(const ValueKey('recent_7000')), findsOneWidget);
    expect(find.byKey(const ValueKey('recent_7100')), findsNothing, reason: 'nobody alive saw 1776');

    await tester.tap(find.byKey(const ValueKey('recent_witness_7000')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('testimony')), 'I watched it on the news.');
    await tester.tap(find.byKey(const ValueKey('witness_save')));
    await tester.pumpAndSettle();
    final item = (requests.lastWhere((r) => r['op'] == 'engage')['items'] as List).single as Map;
    expect((item['kind'], item['event_id'], item['testimony']), ('witness', 7000, 'I watched it on the news.'));
    expect(find.textContaining('Thank you for your testimony'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byKey(const ValueKey('recent_witness_7000')), matching: find.text('You were there')),
        findsOneWidget);

    // A tile opens the event (the snackbar would cover the band).
    ScaffoldMessenger.of(tester.element(find.byType(LatestPage))).hideCurrentSnackBar();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('recent_7001')));
    await tester.pumpAndSettle();
    expect(find.byType(EventDetailPage), findsOneWidget);
  });

  testWidgets('offline shows try again', (tester) async {
    SyncService.instance.client = MockClient((_) async => throw http.ClientException('offline'));
    await pump(tester);
    expect(find.text('Latest entries need a connection.'), findsOneWidget);
    expect(find.byKey(const ValueKey('latest_retry')), findsOneWidget);
  });

  test('Lisaan ud Dawat is a translation language, written right to left', () {
    expect(kTranslationLanguages['lsd'], 'Lisaan ud Dawat');
    expect(textDirectionFor('lsd'), TextDirection.rtl);
  });
}
