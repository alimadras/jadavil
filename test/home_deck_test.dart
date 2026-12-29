import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/pages/today.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/engagement_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';

import 'event_model_test.dart' show loadTodayFixture;

void main() {
  final fixture = loadTodayFixture();
  late List<Map<String, dynamic>> requests;
  var access = 'none';
  var fatimidIds = <int>{};
  var extra = <Map<String, dynamic>>[];
  Map<String, Object?> user() => {'id': 2, 'display_name': 'Plain', 'points': 0, 'fatimid_access': access};

  http.Response ok(Map<String, Object?> b) => http.Response(jsonEncode({'ok': true, ...b}), 200,
      headers: {'content-type': 'application/json; charset=utf-8'});

  setUp(() async {
    access = 'none';
    fatimidIds = {};
    extra = [];
    SharedPreferences.setMockInitialValues({});
    await CalendarService.instance.load();
    await CalendarService.instance.setTodayBasis(TodayBasis.western);
    DBHelper.instance.useMemoryForTest();
    AuthService.instance.resetForTest();
    requests = [];
    SyncService.instance.apiKeyOverride = 'test-key';
    SyncService.instance.client = MockClient((req) async {
      final b = (jsonDecode(req.body) as Map).cast<String, dynamic>();
      requests.add(b);
      switch (b['op']) {
        case 'authGoogle':
          return ok({'token': 'e' * 64, 'user': user()});
        case 'me':
          return ok({'user': user()});
        case 'today':
          final events = [
            for (final e in [...fixture, ...extra])
              {
                ...e,
                if (access == 'approved' && fatimidIds.contains(e['id'])) 'section': 'fatimid',
                'date': {
                  ...(e['date'] as Map).cast<String, dynamic>(),
                  if (b['basis'] == 'western') 'month': b['month'],
                  if (b['basis'] == 'western') 'day': b['day'],
                  if (b['basis'] == 'hijri' && e['date']['hijri'] != null)
                    'hijri': {'y': e['date']['hijri']['y'], 'm': b['month'], 'd': b['day']},
                },
              },
          ];
          return ok({'total': events.length, 'cursor': 'c|0', 'events': events});
        case 'engage':
          return ok({
            'results': [
              for (final it in b['items'] as List) {'client_id': (it as Map)['client_id'], 'ok': true, 'points': 1},
            ],
            'points_awarded': 1,
            'user': user(),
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

  Future<void> pumpDeck(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: buildAppTheme(), home: const Scaffold(body: Today())));
    await tester.pumpAndSettle();
    final deck = find.byKey(const ValueKey('today_view_deck'));
    if (deck.evaluate().isNotEmpty) {
      await tester.tap(deck);
      await tester.pumpAndSettle();
    }
  }

  /// The id of the card the deck shows now.
  int current(WidgetTester tester) {
    final keys = tester
        .widgetList(find.byWidgetPredicate(
            (w) => w.key is ValueKey<String> && (w.key as ValueKey<String>).value.startsWith('mark_relevant_')))
        .map((w) => (w.key as ValueKey<String>).value)
        .toList();
    expect(keys.length, 1, reason: 'one card at a time');
    return int.parse(keys.single.substring('mark_relevant_'.length));
  }

  Iterable<Map<String, dynamic>> engaged() =>
      requests.where((r) => r['op'] == 'engage').expand((r) => (r['items'] as List).cast<Map<String, dynamic>>());

  testWidgets('mark relevant, move to the next card, count the marks', (tester) async {
    await pumpDeck(tester);
    final n = fixture.length;
    expect(find.text('0 of $n marked'), findsOneWidget);
    final first = current(tester);
    await tester.tap(find.byKey(ValueKey('mark_relevant_$first')));
    await tester.pumpAndSettle();
    final item = engaged().single;
    expect((item['event_id'], item['kind'], item['score']), (first, 'relevance', 5));
    expect(find.text('1 of $n marked'), findsOneWidget);
    final second = current(tester);
    expect(second, isNot(first), reason: 'the deck moved on');

    await tester.tap(find.byKey(ValueKey('mark_not_$second')));
    await tester.pumpAndSettle();
    expect(engaged().last['score'], 1);
    expect(find.text('2 of $n marked'), findsOneWidget);
  });

  testWidgets('quick icons: not true opens the verdict sheet; witness only on recent events', (tester) async {
    await pumpDeck(tester);
    final id = current(tester);
    expect(find.byKey(ValueKey('quick_translate_$id')), findsOneWidget);
    expect(find.byKey(ValueKey('quick_alt_date_$id')), findsOneWidget);
    final year = (fixture.firstWhere((e) => e['id'] == id)['date'] as Map)['year'] as int?;
    expect(find.byKey(ValueKey('quick_witness_$id')),
        year != null && year >= DateTime.now().year - 100 ? findsOneWidget : findsNothing);
    await tester.tap(find.byKey(ValueKey('quick_not_true_$id')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('verdict_save')));
    await tester.pumpAndSettle();
    final v = engaged().single;
    expect((v['kind'], v['value']), ('verdict', false));
    expect(find.text('0 of ${fixture.length} marked'), findsOneWidget, reason: 'a verdict is not a relevance mark');
  });

  testWidgets('go to a Hijri date, then a Gregorian one', (tester) async {
    await pumpDeck(tester);
    await tester.tap(find.byKey(const ValueKey('today_pick_date')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('pick_hijri')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('hijri_year')), '1445');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('hijri_go')));
    await tester.pumpAndSettle();
    final h = requests.lastWhere((r) => r['op'] == 'today');
    expect(h['basis'], 'hijri');
    expect(CalendarService.instance.todayBasis.value, TodayBasis.hijri);

    await tester.tap(find.byKey(const ValueKey('today_pick_date')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('pick_gregorian')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    final w = requests.lastWhere((r) => r['op'] == 'today');
    expect(w['basis'], 'western');
    expect(CalendarService.instance.todayBasis.value, TodayBasis.western);
  });
  testWidgets('the deck runs through time; the scrubber jumps to a year', (tester) async {
    await pumpDeck(tester);
    final dated = [
      for (final e in fixture)
        if ((e['date'] as Map)['recurring'] != true && (e['date'] as Map)['jdn'] != null) e,
    ]..sort((a, b) => ((a['date'] as Map)['jdn'] as int).compareTo((b['date'] as Map)['jdn'] as int));
    final hasObservance = dated.length < fixture.length;
    final scrub = find.byKey(const ValueKey('year_scrubber'));
    expect(scrub, findsOneWidget);
    final box = tester.getRect(scrub);

    await tester.tapAt(Offset(box.right - 2, box.center.dy));
    await tester.pumpAndSettle();
    expect(current(tester), dated.last['id'], reason: 'right end = the newest event');
    expect(tester.widget<Text>(find.byKey(const ValueKey('scrubber_year'))).data,
        '${(dated.last['date'] as Map)['display_year']}');

    await tester.tapAt(Offset(box.left + 2, box.center.dy));
    await tester.pumpAndSettle();
    if (hasObservance) {
      expect(tester.widget<Text>(find.byKey(const ValueKey('scrubber_year'))).data, 'Every year',
          reason: 'observances come first');
    } else {
      expect(current(tester), dated.first['id'], reason: 'left end = the oldest event');
    }
  });
  testWidgets('top relevant tiles under the card bring that event up', (tester) async {
    await pumpDeck(tester);
    final here = current(tester);
    expect(find.text('TOP RELEVANT TODAY'), findsOneWidget);
    expect(find.byKey(ValueKey('top_$here')), findsNothing, reason: 'not the card in view');
    final ranked = [for (final e in fixture) if (e['id'] != here) e]..sort((a, b) {
        final sa = a['selected'] == true, sb = b['selected'] == true;
        if (sa != sb) return sa ? -1 : 1;
        final r = ((b['relevance'] as num?) ?? 0).compareTo((a['relevance'] as num?) ?? 0);
        return r != 0 ? r : (a['id'] as int).compareTo(b['id'] as int);
      });
    final top = ranked.first['id'] as int;
    await tester.ensureVisible(find.byKey(ValueKey('top_$top')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('top_$top')));
    await tester.pumpAndSettle();
    expect(current(tester), top, reason: 'the tapped tile is now the main card');
  });
  testWidgets('deck: every Fatimid event plus the 20 most relevant general ones; Fatimid only', (tester) async {
    final base = fixture.firstWhere((e) => (e['date'] as Map)['recurring'] != true);
    extra = [
      for (var i = 0; i < 25; i++)
        {...base, 'id': 1000 + i, 'title': 'Extra event $i', 'selected': false, 'relevance': i / 100},
    ];
    access = 'approved';
    fatimidIds = {fixture[0]['id'] as int, fixture[1]['id'] as int};
    await AuthService.instance.applyServerUser(user());
    expect(AuthService.instance.fatimidApproved, isTrue, reason: 'approved reader');
    await pumpDeck(tester);
    final total = fixture.length + extra.length;
    expect(find.text('0 of 22 marked'), findsOneWidget, reason: '2 Fatimid + top 20 general');
    expect(tester.widget<Text>(find.byKey(const ValueKey('today_capped'))).data,
        'All 2 Fatimid + the 20 most relevant of $total events');

    await tester.tap(find.byKey(const ValueKey('today_fatimid_only')));
    await tester.pumpAndSettle();
    expect(find.text('0 of 2 marked'), findsOneWidget);
    expect(find.byKey(const ValueKey('today_capped')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('today_fatimid_only')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('today_show_all')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('today_view_deck')), findsOneWidget, reason: 'list view shows the whole day');
  });

  testWidgets('no Fatimid chip without access', (tester) async {
    await pumpDeck(tester);
    expect(find.byKey(const ValueKey('today_fatimid_only')), findsNothing);
  });
}
