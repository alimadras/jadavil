import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/pages/event_detail.dart';
import 'package:jadavil/pages/search.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/search_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';

import 'event_model_test.dart' show loadTodayFixture;

void main() {
  final fixture = loadTodayFixture();
  late List<Map<String, dynamic>> requests;

  /// The fixture in the server's search order: no-year first, then by JDN.
  List<Map<String, dynamic>> chrono() => [...fixture]..sort((a, b) {
        int k(Map<String, dynamic> e) =>
            (e['date'] as Map)['recurring'] == true ? -2147483647 : ((e['date'] as Map)['jdn'] as int? ?? -2147483647);
        final c = k(a).compareTo(k(b));
        return c != 0 ? c : (a['id'] as int).compareTo(b['id'] as int);
      });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await CalendarService.instance.load();
    DBHelper.instance.useMemoryForTest();
    AuthService.instance.resetForTest();
    requests = [];
    SyncService.instance.apiKeyOverride = 'test-key';
    // Search answers every query with the whole fixture, 2 a page.
    SyncService.instance.client = MockClient((req) async {
      final b = (jsonDecode(req.body) as Map).cast<String, dynamic>();
      requests.add(b);
      if (b['op'] == 'search') {
        final all = chrono();
        final from = b['cursor'] == null ? 0 : int.parse(b['cursor'] as String);
        final page = all.skip(from).take(2).toList();
        final more = from + 2 < all.length;
        return http.Response(
            jsonEncode({'ok': true, 'total': all.length, 'events': page, 'cursor': more ? '${from + 2}' : null, 'more': more}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      }
      if (b['op'] == 'event') {
        final e = fixture.firstWhere((e) => e['id'] == b['id']);
        return http.Response(jsonEncode({'ok': true, 'event': e}), 200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      }
      return http.Response(jsonEncode({'ok': false, 'error': 'op'}), 400);
    });
  });

  tearDown(() => SyncService.instance.apiKeyOverride = null);

  Future<void> pumpSearch(WidgetTester tester, {SearchQuery? initial}) async {
    tester.view.physicalSize = const Size(480, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: buildAppTheme(), home: SearchPage(initial: initial)));
    await tester.pumpAndSettle();
  }

  Iterable<Map<String, dynamic>> searches() => requests.where((r) => r['op'] == 'search');

  testWidgets('an empty search asks for something; nothing is sent', (tester) async {
    await pumpSearch(tester);
    await tester.tap(find.byKey(const ValueKey('search_go')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Type a word'), findsOneWidget);
    expect(searches(), isEmpty);
  });

  testWidgets('words: results oldest first, paged; browse earlier / later across pages', (tester) async {
    await pumpSearch(tester);
    await tester.enterText(find.byKey(const ValueKey('search_text')), 'battle');
    await tester.tap(find.byKey(const ValueKey('search_go')));
    await tester.pumpAndSettle();
    expect(searches().single['q'], 'battle');
    expect(searches().single['calendar'], 'western');
    expect(find.text('${fixture.length} results · oldest first'), findsOneWidget);
    final order = chrono().map((e) => e['id'] as int).toList();
    expect(find.byKey(ValueKey('result_${order[0]}')), findsOneWidget);
    expect(find.byKey(ValueKey('result_${order[2]}')), findsNothing, reason: 'first page holds 2');

    await tester.tap(find.byKey(ValueKey('result_${order[1]}')));
    await tester.pumpAndSettle();
    expect(find.byType(EventDetailPage), findsOneWidget);
    String pos() => tester.widget<Text>(find.byKey(const ValueKey('browse_pos'))).data!;
    expect(pos(), '2 of ${fixture.length}');
    await tester.tap(find.byKey(const ValueKey('browse_next')));
    await tester.pumpAndSettle();
    expect(pos(), '3 of ${fixture.length}', reason: 'the next page was fetched');
    expect(searches().last['cursor'], '2');
    expect(find.byKey(ValueKey('browse_${order[2]}')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('browse_prev')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('browse_prev')));
    await tester.pumpAndSettle();
    expect(pos(), '1 of ${fixture.length}');
    expect(tester.widget<TextButton>(find.byKey(const ValueKey('browse_prev'))).onPressed, isNull,
        reason: 'nothing earlier than the first');
  });

  testWidgets('person, place, source and a Hijri BH year go to the server', (tester) async {
    await pumpSearch(tester);
    await tester.tap(find.byKey(const ValueKey('search_more_fields')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('search_person')), 'Washington');
    await tester.enterText(find.byKey(const ValueKey('search_place')), 'Trenton');
    await tester.enterText(find.byKey(const ValueKey('search_source')), 'Wikipedia');
    await tester.tap(find.text('Hijri'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('search_year')), '-5');
    await tester.ensureVisible(find.byKey(const ValueKey('search_go')));
    await tester.tap(find.byKey(const ValueKey('search_go')));
    await tester.pumpAndSettle();
    final b = searches().single;
    expect([b['person'], b['place'], b['source'], b['calendar'], b['year']],
        ['Washington', 'Trenton', 'Wikipedia', 'hijri', -5]);
    expect(b.containsKey('q'), isFalse, reason: 'empty fields are not sent');
  });

  testWidgets('a person on an event page searches for them', (tester) async {
    final e = fixture.firstWhere((e) => (e['people'] as List).isNotEmpty);
    final name = ((e['people'] as List).first as Map)['name'] as String;
    tester.view.physicalSize = const Size(480, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final ev = await SyncService.instance.loadEvent(e['id'] as int);
    await tester.pumpWidget(MaterialApp(theme: buildAppTheme(), home: EventDetailPage(event: ev!)));
    await tester.pumpAndSettle();
    final tile = find.byKey(ValueKey('person_search_$name'));
    await tester.ensureVisible(tile);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.byType(SearchPage), findsOneWidget);
    expect(searches().single['person'], name);
  });
}
