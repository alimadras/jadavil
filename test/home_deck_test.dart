import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/pages/latest.dart';
import 'package:jadavil/pages/today.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/engagement_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/top_cards.dart';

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
        case 'latest':
          final fresh = [
            for (var i = 0; i < 4; i++) {...fixture[i], 'id': 9000 - i, 'title': 'Just added $i'},
          ];
          return ok({'events': fresh, 'more': false, 'before_id': null});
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

  /// The deck on the whole day, or on the short edition it opens with.
  Future<void> pumpDeck(WidgetTester tester, {bool whole = true}) async {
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
    if (whole) {
      await tester.tap(find.byKey(const ValueKey('today_filter_all')));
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

  List<Map<String, dynamic>> extraEvents(int n) {
    final base = fixture.firstWhere((e) => (e['date'] as Map)['recurring'] != true);
    return [
      for (var i = 0; i < n; i++)
        {...base, 'id': 1000 + i, 'title': 'Extra event $i', 'selected': false, 'relevance': i / 100},
    ];
  }

  testWidgets('opens on a short edition: every Fatimi event, then twenty others', (tester) async {
    extra = extraEvents(25);
    access = 'approved';
    fatimidIds = {fixture[0]['id'] as int, 1000};
    await AuthService.instance.applyServerUser(user());
    await pumpDeck(tester, whole: false);
    expect(find.text('0 of 22 marked'), findsOneWidget);
    expect(fatimidIds, contains(current(tester)), reason: 'Fatimi first');
    expect(find.byType(TopRelevantStrip), findsNothing, reason: 'the edition is the top already');
    expect(find.byKey(const ValueKey('year_scrubber')), findsNothing);
  });

  testWidgets('marking never swaps the edition; its end opens the whole day', (tester) async {
    extra = extraEvents(25);
    final total = fixture.length + extra.length;
    await pumpDeck(tester, whole: false);
    final seen = <int>{};
    for (var i = 0; i < 20; i++) {
      final id = current(tester);
      expect(seen.add(id), isTrue, reason: 'a new card each time');
      await tester.tap(find.byKey(ValueKey('mark_not_$id')));
      await tester.pumpAndSettle(const Duration(milliseconds: 500));
      if (i < 19) expect(find.text('${i + 1} of 20 marked'), findsOneWidget);
    }
    expect(find.text("That's the day"), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('deck_explore_all')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('deck_explore_all')));
    await tester.pumpAndSettle();
    expect(find.text('20 of $total marked'), findsOneWidget);
    expect(find.byKey(const ValueKey('year_scrubber')), findsOneWidget);
  });

  testWidgets('lesser-known births stay hidden until asked for', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    final birth = fixture.firstWhere((e) => e['category'] == 'birth');
    extra = [
      for (var i = 0; i < 20; i++) {...birth, 'id': 2000 + i, 'relevance': i / 100},
    ];
    await tester.pumpWidget(MaterialApp(theme: buildAppTheme(), home: const Scaffold(body: Today())));
    addTearDown(tester.view.reset);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('today_filter_all')));
    await tester.pumpAndSettle();
    final total = fixture.length + 20;
    expect(find.text('0 of ${total - 11} marked'), findsOneWidget, reason: '21 births, the top 10 kept');
    final chip = find.byKey(const ValueKey('today_minor_lives'));
    await tester.ensureVisible(chip);
    await tester.pumpAndSettle();
    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(find.text('0 of $total marked'), findsOneWidget);
  });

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

  testWidgets('quick icons: correct opens the correction sheet; witness only on recent events', (tester) async {
    await pumpDeck(tester);
    final id = current(tester);
    expect(find.byKey(ValueKey('quick_translate_$id')), findsOneWidget);
    expect(find.byKey(ValueKey('quick_not_true_$id')), findsNothing, reason: 'replaced by corrections');
    final ev = fixture.firstWhere((e) => e['id'] == id);
    final askPlace = ev['place'] == null && ev['category'] != 'observance';
    expect(find.byKey(ValueKey('quick_add_place_$id')), askPlace ? findsOneWidget : findsNothing);
    final year = (fixture.firstWhere((e) => e['id'] == id)['date'] as Map)['year'] as int?;
    expect(find.byKey(ValueKey('quick_witness_$id')),
        year != null && year >= DateTime.now().year - 100 ? findsOneWidget : findsNothing);
    await tester.tap(find.byKey(ValueKey('quick_correct_$id')));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('correction_field')), matching: find.text('Title')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('corr_title')), 'A better title');
    await tester.enterText(find.byKey(const ValueKey('source_title')), 'A chronicle');
    await tester.ensureVisible(find.byKey(const ValueKey('corr_save')));
    await tester.tap(find.byKey(const ValueKey('corr_save')));
    await tester.pumpAndSettle();
    final v = engaged().single;
    expect((v['kind'], v['field'], v['title']), ('correction', 'title', 'A better title'));
    expect(find.text('0 of ${fixture.length} marked'), findsOneWidget, reason: 'a correction is not a relevance mark');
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
    expect(find.text('MOST RELEVANT TODAY'), findsOneWidget);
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
  testWidgets('deck: every event of the day can be marked; tiles show the top 20; Fatimi only', (tester) async {
    extra = extraEvents(25);
    access = 'approved';
    fatimidIds = {fixture[0]['id'] as int, fixture[1]['id'] as int};
    await AuthService.instance.applyServerUser(user());
    expect(AuthService.instance.fatimidApproved, isTrue, reason: 'approved reader');
    await pumpDeck(tester);
    final total = fixture.length + extra.length;
    expect(find.text('0 of $total marked'), findsOneWidget, reason: 'no cap: the whole day');
    expect(find.byKey(const ValueKey('today_capped')), findsNothing);
    final tiles = tester.widget<TopRelevantStrip>(find.byType(TopRelevantStrip)).events;
    final here = current(tester);
    final fatimidTiles = fatimidIds.where((id) => id != here).length;
    expect(tiles.length, 20 + fatimidTiles, reason: 'every Fatimi event, then the top 20');
    expect(tiles.take(fatimidTiles).every((e) => e.section == 'fatimid'), isTrue, reason: 'Fatimi first');

    await tester.ensureVisible(find.byKey(const ValueKey('today_fatimid_only')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('today_fatimid_only')));
    await tester.pumpAndSettle();
    expect(find.text('0 of 2 marked'), findsOneWidget);
  });

  testWidgets('New in Jadavil tiles sit under the most relevant ones; See all opens the page', (tester) async {
    await pumpDeck(tester);
    final strip = find.byKey(const ValueKey('latest_strip'));
    await tester.ensureVisible(strip);
    await tester.pumpAndSettle();
    expect(find.text('NEW IN JADAVIL'), findsOneWidget);
    expect(find.byKey(const ValueKey('new_9000')), findsOneWidget);
    expect(tester.getTopLeft(strip).dy, greaterThan(tester.getTopLeft(find.byKey(const ValueKey('top_relevant'))).dy),
        reason: 'below the most relevant tiles');
    expect(tester.getSize(find.byKey(const ValueKey('new_9000'))).height,
        lessThan(tester.getSize(find.byKey(const ValueKey('top_relevant'))).height),
        reason: 'smaller than the relevant tiles');
    await tester.tap(find.byKey(const ValueKey('latest_see_all')));
    await tester.pumpAndSettle();
    expect(find.byType(LatestPage), findsOneWidget);
    expect(find.byKey(const ValueKey('latest_card_9000')), findsOneWidget);
  });

  testWidgets('no Fatimi chip without access', (tester) async {
    await pumpDeck(tester);
    expect(find.byKey(const ValueKey('today_fatimid_only')), findsNothing);
  });
}
