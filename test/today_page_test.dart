import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/calendar/hijri.dart';
import 'package:jadavil/pages/today.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';

import 'event_model_test.dart' show loadTodayFixture;

void main() {
  final fixture = loadTodayFixture();
  late List<Map<String, dynamic>> requests;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await CalendarService.instance.load();
    DBHelper.instance.useMemoryForTest();
    requests = [];
    SyncService.instance.apiKeyOverride = 'test-key';
    SyncService.instance.client = MockClient((req) async {
      final body = (jsonDecode(req.body) as Map).cast<String, dynamic>();
      if (body['op'] != 'latest') requests.add(body); // the New in Jadavil strip
      expect(req.headers['X-Api-Key'], 'test-key');
      // Serve the fixture for whatever day is asked, re-dated to it.
      if (body['op'] == 'today') {
        final events = [
          for (final e in fixture)
            {
              ...e,
              'date': {
                ...(e['date'] as Map).cast<String, dynamic>(),
                if (body['basis'] == 'western') 'month': body['month'],
                if (body['basis'] == 'western') 'day': body['day'],
                if (body['basis'] == 'hijri' && e['date']['hijri'] != null)
                  'hijri': {'y': e['date']['hijri']['y'], 'm': body['month'], 'd': body['day']},
              },
            },
        ];
        return http.Response(
            jsonEncode({'ok': true, 'total': events.length, 'cursor': 'c|0', 'events': events}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      }
      return http.Response(jsonEncode({'ok': false, 'error': 'op'}), 400);
    });
  });

  tearDown(() => SyncService.instance.apiKeyOverride = null);

  Widget app() => MaterialApp(theme: buildAppTheme(), home: const Scaffold(body: Today()));

  /// The whole day as a list (the deck shows one card at a time).
  Future<void> toList(WidgetTester tester) async {
    final b = find.byKey(const ValueKey('today_view_list'));
    if (b.evaluate().isNotEmpty) {
      await tester.tap(b);
      await tester.pumpAndSettle();
    }
  }

  /// A tall surface so every card of the fixture is built (ListView is lazy).
  void tall(WidgetTester tester) {
    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  testWidgets('loads cards for today and opens the detail page', (tester) async {
    tall(tester);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    await toList(tester);
    final day = requests.where((r) => r['op'] != 'latest').toList();
    expect(day.single['op'], 'today');
    expect(day.single['basis'], 'western');
    expect(requests.single['month'], DateTime.now().month);
    expect(find.textContaining('All · ${fixture.length}'), findsOneWidget);
    expect(find.text('Verified'), findsOneWidget);
    expect(find.text('1776'), findsOneWidget);
    expect(find.text('1190 AH'), findsOneWidget);
    expect(find.text('Every year'), findsOneWidget);
    expect(find.text('Location needed'), findsOneWidget);

    await tester.tap(find.textContaining('In the Battle of Trenton').first);
    await tester.pumpAndSettle();
    expect(find.text('SOURCES'), findsOneWidget);
    expect(find.text('George Washington'), findsOneWidget);
    expect(find.textContaining('16 Zilqadah'), findsWidgets);
  });

  testWidgets('second visit is served from the cache', (tester) async {
    tall(tester);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await toList(tester);
    expect(requests.where((r) => r['op'] == 'today').length, 1, reason: 'the day came from the cache');
    expect(find.text('1776'), findsOneWidget);
  });

  testWidgets('category filter', (tester) async {
    tall(tester);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await toList(tester);
    await tester.tap(find.textContaining('Births · 1'));
    await tester.pumpAndSettle();
    expect(find.text('1776'), findsNothing);
    expect(find.textContaining('Ramos-Horta'), findsWidgets);
  });

  testWidgets('Hijri basis asks for the adjusted Hijri day', (tester) async {
    tall(tester);
    await CalendarService.instance.setTodayBasis(TodayBasis.hijri);
    await CalendarService.instance.setAdjust(1);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final h = CalendarService.instance.calendar.value
        .fromJdn(jdnOfDateTime(DateTime.now()));
    expect(requests.last['basis'], 'hijri');
    expect([requests.last['month'], requests.last['day']], [h.month, h.day]);
    expect(find.text('Every year'), findsNothing); // no observances on Hijri days
  });

  testWidgets('offline with nothing cached shows a retry card', (tester) async {
    SyncService.instance.client = MockClient((_) async => throw http.ClientException('down'));
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(find.text("Couldn't reach Jadavil"), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
  });

  testWidgets('next day arrow loads that day', (tester) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Next day'));
    await tester.pumpAndSettle();
    final tomorrow = DateTime.now().add(const Duration(days: 1));
    expect(requests.last['day'], tomorrow.day);
    expect(find.byTooltip('Back to today'), findsOneWidget);
  });
}
