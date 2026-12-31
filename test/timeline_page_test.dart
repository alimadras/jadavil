import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/calendar/hijri.dart';
import 'package:jadavil/pages/event_detail.dart';
import 'package:jadavil/pages/timeline.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/engagement_service.dart';
import 'package:jadavil/services/reading_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/services/timeline_service.dart';
import 'package:jadavil/theme.dart';

import 'event_model_test.dart' show loadTodayFixture;

void main() {
  final siege = westernToJdn(1453, 5, 29);
  final items = [
    {'id': 1, 'category': 'event', 'title': 'Fall of Constantinople', 'jdn': siege, 'year': 1453,
     'precision': 'day', 'relevance': 0.95, 'selected': true, 'status': 'verified',
     'place': {'name': 'Constantinople', 'country': 'Turkey', 'region': 'Europe'}},
    {'id': 2, 'category': 'birth', 'title': 'A minor poet is born', 'jdn': siege + 9, 'year': 1453,
     'precision': 'day', 'relevance': 0.2, 'selected': false, 'status': 'pending',
     'place': {'name': 'Herat', 'country': 'Afghanistan', 'region': 'Asia'}},
  ];
  final fatimi = {'id': 3, 'category': 'event', 'title': 'Jamea at Surat', 'jdn': siege + 5, 'year': 1453,
      'precision': 'day', 'relevance': 0.5, 'selected': false, 'status': 'verified', 'section': 'fatimid',
      'place': {'name': 'Surat', 'country': 'India', 'region': 'Asia'}};
  late List<Map<String, dynamic>> requests;
  late bool approved;

  http.Response ok(Map<String, Object?> b) => http.Response(jsonEncode({'ok': true, ...b}), 200,
      headers: {'content-type': 'application/json; charset=utf-8'});

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await CalendarService.instance.load();
    await ReadingService.instance.load();
    DBHelper.instance.useMemoryForTest();
    AuthService.instance.resetForTest();
    TimelineService.instance.resetForTest();
    requests = [];
    approved = false;
    SyncService.instance.apiKeyOverride = 'test-key';
    SyncService.instance.client = MockClient((req) async {
      final b = (jsonDecode(req.body) as Map).cast<String, dynamic>();
      requests.add(b);
      switch (b['op']) {
        case 'range':
          final s = b['start_jdn'] as int, e = b['end_jdn'] as int;
          final regions = (b['regions'] as List?)?.cast<String>();
          final sections = (b['sections'] as List?)?.cast<String>();
          return ok({
            'items': [
              for (final i in [...items, if (approved) fatimi])
                if ((i['jdn'] as int) >= s && (i['jdn'] as int) <= e &&
                    (sections == null || sections.contains(i['section'] ?? 'general')) &&
                    (regions == null || regions.contains((i['place'] as Map)['region'])))
                  i
            ],
            'more': false,
          });
        case 'authGoogle':
        case 'me':
          return ok({
            if (b['op'] == 'authGoogle') 'token': 'e' * 64,
            'user': {'id': 2, 'display_name': 'Plain', 'points': 0,
                     'fatimid_access': approved ? 'approved' : 'none'},
          });
        case 'placeFacets':
          return ok({
            'regions': [
              {'name': 'Europe', 'count': 10, 'countries': [{'name': 'Turkey', 'count': 4}]},
              {'name': 'Asia', 'count': 8, 'countries': [{'name': 'Afghanistan', 'count': 2}]},
            ],
          });
        case 'event':
          final ev = Map<String, dynamic>.from(loadTodayFixture().first)
            ..['id'] = b['id']
            ..['title'] = 'Fall of Constantinople';
          return ok({'event': ev});
        case 'myEngagements':
          return ok({'items': []});
        case 'discussion':
          return ok({'items': [], 'more': false});
        case 'proposals':
          return ok({'translations': [], 'alt_dates': []});
      }
      return http.Response(jsonEncode({'ok': false, 'error': 'op'}), 400);
    });
  });

  tearDown(() {
    SyncService.instance.apiKeyOverride = null;
    AuthService.instance.resetForTest();
  });

  Future<void> pump(WidgetTester tester, double start, double end) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(body: Timeline(initialStart: start, initialEnd: end)),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('zoomed out: the great event; zooming in reveals the small one', (tester) async {
    await pump(tester, siege + 4.5 - 365.0 * 300, siege + 4.5 + 365.0 * 300);
    expect(find.text('Fall of Constantinople'), findsOneWidget);
    // Same bucket: the great event above the axis, the next one below it.
    expect(find.text('A minor poet is born'), findsOneWidget, reason: 'second label of the bucket');
    expect(tester.getTopLeft(find.text('A minor poet is born')).dy,
        greaterThan(tester.getTopLeft(find.text('Fall of Constantinople')).dy + 54),
        reason: 'below the axis, under the top event');
    // One timeline on a tall screen: the boxes grow into the room.
    final box = tester.getSize(find.ancestor(of: find.text('Fall of Constantinople'), matching: find.byType(Container)).first);
    expect(box.height, greaterThan(54));
    expect(box.height, lessThanOrEqualTo(140));
    expect(requests.where((r) => r['op'] == 'range'), isNotEmpty);
    expect(requests.first['limit'], TimelineService.tileLimit);

    for (var i = 0;
        i < 14 && tester.widget<Text>(find.byKey(const ValueKey('tl_range'))).data != '1453';
        i++) {
      await tester.tap(find.byKey(const ValueKey('tl_zoom_in')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
    }
    expect(find.text('A minor poet is born'), findsOneWidget);
    expect(find.text('Fall of Constantinople'), findsOneWidget, reason: 'zooming in never hides it');
    expect(find.byKey(const ValueKey('tl_range')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('tl_range'))).data, '1453');

    // Calendar toggle relabels.
    await tester.tap(find.byKey(const ValueKey('tl_calendar')));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(const ValueKey('tl_range'))).data, '857 AH');

    // Tap opens the event.
    await tester.tap(find.byKey(const ValueKey('tl_1')));
    await tester.pumpAndSettle();
    expect(find.byType(EventDetailPage), findsOneWidget);
    expect(requests.any((r) => r['op'] == 'event' && r['id'] == 1), isTrue);
  });

  testWidgets('pinch zoom keeps the day under the fingers', (tester) async {
    await pump(tester, siege - 3650.0, siege + 3650.0);
    final before = tester.widget<Text>(find.byKey(const ValueKey('tl_range'))).data;
    final canvas = tester.getCenter(find.byKey(const ValueKey('tl_canvas')));
    final a = await tester.startGesture(canvas - const Offset(40, 0));
    final b = await tester.startGesture(canvas + const Offset(40, 0));
    await a.moveBy(const Offset(-120, 0));
    await b.moveBy(const Offset(120, 0));
    await a.up();
    await b.up();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    final after = tester.widget<Text>(find.byKey(const ValueKey('tl_range'))).data;
    expect(before, '1443 – 1463');
    expect(after, isNot(before));
    expect(after, contains('145'));
  });

  testWidgets('filters: lanes per region', (tester) async {
    await pump(tester, siege - 3.0, siege + 12.0);
    expect(find.byKey(const ValueKey('tl_view')), findsNothing, reason: 'only approved readers have two histories');
    expect(find.text('A minor poet is born'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tl_filters')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('tl_region_check_Europe')));
    await tester.tap(find.byKey(const ValueKey('tl_region_check_Asia')));
    await tester.tap(find.byKey(const ValueKey('tl_lanes')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('tl_apply')));
    await tester.pumpAndSettle();
    expect(find.text('EUROPE'), findsOneWidget);
    expect(find.text('ASIA'), findsOneWidget);
    expect(find.text('Fall of Constantinople'), findsOneWidget);
    expect(find.text('A minor poet is born'), findsOneWidget);
    final lanes = requests.where((r) => r['op'] == 'range' && r['regions'] != null).map((r) => r['regions']);
    expect(lanes, containsAll([['Asia'], ['Europe']]));
    // Each lane only holds its region's events.
    final euroY = tester.getTopLeft(find.text('Fall of Constantinople')).dy;
    final asiaY = tester.getTopLeft(find.text('A minor poet is born')).dy;
    expect(asiaY, lessThan(euroY), reason: 'lanes in name order: Asia above Europe');
    // Removing a region chip leaves one lane.
    await tester.tap(find.descendant(of: find.widgetWithText(InputChip, 'Asia'), matching: find.byTooltip('Delete')));
    await tester.pumpAndSettle();
    expect(find.text('ASIA'), findsNothing);
    expect(find.text('A minor poet is born'), findsNothing);
  });

  group('approved for the Fatimi section', () {
    setUp(() async {
      approved = true;
      AuthService.instance.googleIdTokenOverride = () async => 'g';
      await AuthService.instance.signInWithGoogle();
      await EngagementService.instance.drain();
    });

    Set<String> rangeSections() => {
          for (final r in requests)
            if (r['op'] == 'range') '${r['sections']}',
        };
    double y(WidgetTester tester, String text) => tester.getTopLeft(find.text(text)).dy;

    testWidgets('two timelines by default; Fatimi only; combined', (tester) async {
      await pump(tester, siege - 3.0, siege + 12.0);
      expect(find.text('FATIMI HISTORY'), findsOneWidget);
      expect(find.text('OTHER HISTORY'), findsOneWidget);
      expect(rangeSections(), {'[fatimid]', '[general]'});
      expect(y(tester, 'Jamea at Surat'), lessThan(y(tester, 'OTHER HISTORY')));
      expect(y(tester, 'Fall of Constantinople'), greaterThan(y(tester, 'OTHER HISTORY')));

      await tester.tap(find.text('Fatimi only'));
      await tester.pumpAndSettle();
      expect(find.text('Jamea at Surat'), findsOneWidget);
      expect(find.text('Fall of Constantinople'), findsNothing);
      expect(find.text('OTHER HISTORY'), findsNothing);

      requests.clear();
      await tester.tap(find.text('Combined'));
      await tester.pumpAndSettle();
      expect(rangeSections(), {'null'}, reason: 'one timeline of every section');
      expect(find.text('Jamea at Surat'), findsOneWidget);
      expect(find.text('Fall of Constantinople'), findsOneWidget);
      expect(find.text('FATIMI HISTORY'), findsNothing);
    });

    testWidgets('by region: the other history splits, or the Fatimi one on its own', (tester) async {
      await pump(tester, siege - 3.0, siege + 12.0);
      await tester.tap(find.byKey(const ValueKey('tl_filters')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('tl_region_check_Europe')));
      await tester.tap(find.byKey(const ValueKey('tl_region_check_Asia')));
      await tester.tap(find.byKey(const ValueKey('tl_lanes')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('tl_apply')));
      await tester.pumpAndSettle();
      expect(find.text('FATIMI HISTORY'), findsOneWidget);
      expect(find.text('OTHER HISTORY'), findsNothing);
      expect(y(tester, 'Jamea at Surat'), lessThan(y(tester, 'ASIA')), reason: 'the Fatimi timeline stays whole');
      expect(y(tester, 'ASIA'), lessThan(y(tester, 'EUROPE')));

      await tester.tap(find.text('Fatimi only'));
      await tester.pumpAndSettle();
      expect(find.text('FATIMI HISTORY'), findsNothing);
      expect(y(tester, 'Jamea at Surat'), inExclusiveRange(y(tester, 'ASIA'), y(tester, 'EUROPE')));
      expect(find.text('Fall of Constantinople'), findsNothing);
    });

    testWidgets('access ending goes back to one timeline', (tester) async {
      await pump(tester, siege - 3.0, siege + 12.0);
      expect(find.text('FATIMI HISTORY'), findsOneWidget);
      approved = false;
      await AuthService.instance.refreshUser();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tl_view')), findsNothing);
      expect(find.text('FATIMI HISTORY'), findsNothing);
      expect(find.text('Jamea at Surat'), findsNothing);
      expect(find.text('Fall of Constantinople'), findsOneWidget);
    });
  });
}
