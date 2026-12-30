import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/models/event.dart';
import 'package:jadavil/pages/event_detail.dart';
import 'package:jadavil/pages/my_contributions.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/engagement_service.dart';
import 'package:jadavil/services/reading_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/engage_sheets.dart' show describeCorrection;

import 'event_model_test.dart' show loadTodayFixture;

void main() {
  final fixture = loadTodayFixture();
  Map<String, dynamic> byId(int id) => fixture.firstWhere((e) => e['id'] == id);
  final base = byId(37); // Battle of Trenton, 26 December 1776
  final corrected = {
    ...base,
    'title': 'Battle of Trenton (corrected)',
    'corrections': {
      'title': {
        'original': base['title'],
        'sources': [
          {'title': 'Letters'},
        ],
        'support': 3.9,
        'by_admin': false,
      },
      'date': {
        'original': {
          'year': 1776, 'display_year': 1776, 'month': 12, 'day': 25, 'precision': 'day',
          'calendar_origin': 'western', 'jdn': 2370090,
        },
        'sources': [],
        'support': 0,
        'by_admin': true,
      },
    },
  };
  // A death with no place: readers can add it.
  final placeless = {...byId(345), 'place': null, 'needs_location': true};

  Map<String, Object?> item(int id, String title, int year) =>
      {'id': id, 'title': title, 'category': 'event', 'section': 'general', 'year': year, 'precision': 'day', 'jdn': 0};
  final thread = [item(345, 'Death in 268', 268), item(37, 'Battle of Trenton (corrected)', 1776), item(32, 'In 1811', 1811)];

  late List<Map<String, dynamic>> requests;
  late Map<String, Object?> contributions;
  Map<String, dynamic>? served; // the `event` op answers this instead, when set
  var extraCorrections = <Map<String, Object?>>[]; // more of 37's proposals
  var bookThreads = <Map<String, Object?>>[]; // 37's source threads, when set

  http.Response ok(Map<String, Object?> b) => http.Response(jsonEncode({'ok': true, ...b}), 200,
      headers: {'content-type': 'application/json; charset=utf-8'});

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await CalendarService.instance.load();
    await ReadingService.instance.load();
    DBHelper.instance.useMemoryForTest();
    AuthService.instance.resetForTest();
    requests = [];
    contributions = {'items': [], 'more': false, 'totals': {}, 'grants': [], 'grants_total': 0};
    served = null;
    extraCorrections = [];
    bookThreads = [];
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
          final id = body['id'] as int;
          if (served != null && served!['id'] == id) return ok({'event': served});
          return ok({'event': id == 37 ? corrected : (id == 345 ? placeless : byId(id))});
        case 'myEngagements':
          return ok({'items': []});
        case 'discussion':
          return ok({'items': [], 'more': false});
        case 'proposals':
          return ok({
            'translations': [],
            'alt_dates': [],
            'corrections': body['event_id'] == 37
                ? [
                    {'id': 60, 'field': 'title', 'value': {'title': 'Battle of Trenton (corrected)'},
                     'source': {'title': 'Letters'}, 'author': 'Fatema S.', 'mine': false, 'my_vote': true,
                     'support': 3.9, 'needed': 3.0, 'applied': true, 'decision': null},
                    {'id': 61, 'field': 'place', 'value': {'name': 'Princeton', 'country': 'United States'},
                     'author': 'Husain A.', 'mine': false, 'my_vote': null, 'support': 1.3, 'needed': 3.0,
                     'applied': false, 'decision': null},
                    ...extraCorrections,
                  ]
                : [],
            'links': body['event_id'] == 37
                ? [
                    {'id': 62, 'event': {'id': 32, 'title': 'In 1811', 'year': 1811}, 'author': 'Plain',
                     'mine': true, 'my_vote': null, 'support': 1.3, 'needed': 2.0, 'shown': false, 'decision': null},
                  ]
                : [],
          });
        case 'chronology':
          if (body['event_id'] != 37) return ok({'event_id': body['event_id'], 'threads': []});
          return ok({
            'event_id': 37,
            'threads': [
              {'kind': 'topic', 'id': 77, 'title': 'American Revolutionary War', 'subtitle': 'war of independence',
               'total': 3, 'position': 1, 'offset': 0, 'events': thread},
              ...bookThreads,
            ],
          });
        case 'nearby':
          return ok({
            'unit': 'day',
            'events': switch (body['step']) {
              0 => [item(50, 'Also on 26 December 1776', 1776), item(51, 'Another that day', 1776)],
              -1 => [item(49, 'On Christmas Day 1776', 1776)],
              _ => <Object>[],
            },
          });
        case 'thread' when body['kind'] == 'source':
          return ok({'kind': 'source', 'id': body['id'], 'title': 'Uyun al-Akhbar', 'total': 4, 'offset': 0,
                     'events': [item(37, 'Battle of Trenton (corrected)', 1776), item(52, 'Next in the book', 1777),
                                item(53, 'After that', 1778), item(54, 'Later still', 1779)],
                     'truncated': false});
        case 'thread':
          return ok({'kind': body['kind'], 'id': body['id'], 'title': 'American Revolutionary War', 'total': 3,
                     'events': thread, 'truncated': false});
        case 'vote':
          return ok({'points': 1, 'status': 'verified', 'user': user});
        case 'withdraw':
          return ok({'withdrawn': true, 'points': -5, 'user': user});
        case 'places':
          return ok({
            'places': [
              if ((body['q'] as String).toLowerCase().startsWith('rom'))
                {'id': 900, 'name': 'Rome', 'country': 'Italy', 'region': 'Europe', 'events': 12},
            ],
          });
        case 'people':
          return ok({
            'people': [
              if ((body['q'] as String).toLowerCase().contains('muizz'))
                {'id': 41, 'name': 'Al-Muizz', 'description': 'Fatimid caliph', 'events': 7},
            ],
          });
        case 'engage':
          return ok({
            'results': [
              for (final it in body['items'] as List) {'client_id': (it as Map)['client_id'], 'ok': true, 'points': 5},
            ],
            'points_awarded': 5,
            'user': user,
          });
        case 'myContributions':
          return ok({...contributions, 'user': user});
      }
      return http.Response(jsonEncode({'ok': false, 'error': 'op'}), 400);
    });
    AuthService.instance.googleIdTokenOverride = () async => 'g';
  });

  tearDown(() {
    SyncService.instance.apiKeyOverride = null;
    AuthService.instance.resetForTest();
  });

  Future<void> signIn() async {
    await AuthService.instance.signInWithGoogle();
    await EngagementService.instance.drain();
  }

  Future<void> tall(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Future<void> reveal(WidgetTester tester, Finder f) async {
    await tester.scrollUntilVisible(f, 200, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
  }

  test('corrections round-trip through the cache', () {
    final e = HistEvent.fromJson(corrected);
    expect(e.correctionOf('title')!.originalTitle, base['title']);
    expect(e.correctionOf('date')!.byAdmin, isTrue);
    expect(e.correctionOf('place'), isNull);
    final again = HistEvent.fromJson(jsonDecode(jsonEncode(e.toJson())) as Map<String, dynamic>);
    expect(again.correctionOf('title')!.sources.single['title'], 'Letters');
    expect(again.correctionOf('date')!.originalMap!['jdn'], 2370090);
  });

  test('a correction reads as one line', () {
    expect(describeCorrection('title', {'title': 'New title'}), 'Title: New title');
    expect(describeCorrection('place', {'name': 'Cairo', 'country': 'Egypt'}), 'Place: Cairo · Egypt (new)');
    expect(describeCorrection('place', {'place_id': 4, 'name': 'Cairo', 'country': 'Egypt'}), 'Place: Cairo · Egypt');
    expect(describeCorrection('person', {'person_id': 9, 'name': 'Al-Muizz'}), 'Add Al-Muizz');
    expect(describeCorrection('person', {'name': 'Jawhar', 'description': 'general'}), 'Add Jawhar (new) · general');
    expect(EngagementService.correctionKey({'field': 'person', 'person': {'id': 9}}), 'person:9');
    expect(EngagementService.correctionKey({'field': 'person', 'person': {'name': ' Jawhar  al-Siqilli '}}),
        'person:n:jawhar al-siqilli');
    expect(EngagementService.correctionKey({'field': 'title'}), 'title');
    expect(
        describeCorrection('date', {
          'date': {'calendar': 'hijri', 'year': 362, 'month': 9, 'day': 7, 'precision': 'day'},
        }),
        'Date: 7 Ramadaan al-Moazzam 362 AH');
    expect(
        describeContribution({
          'kind': 'correction', 'field': 'title', 'value': {'title': 'X'}, 'source': {'title': 'B'},
        }),
        'Correction · Title: X · source: B');
  });

  testWidgets('event page: corrected fields say what they were; chronology; proposals', (tester) async {
    await tall(tester);
    await signIn();
    await tester.pumpWidget(
        MaterialApp(theme: buildAppTheme(), home: EventDetailPage(event: HistEvent.fromJson(corrected))));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('corrected_title')), findsOneWidget);
    expect(find.textContaining('Title corrected by readers · originally "${base['title']}" · source: Letters'),
        findsOneWidget);
    expect(find.textContaining('Date corrected by the editors · originally recorded as 25 December 1776'),
        findsOneWidget);
    expect(find.byKey(const ValueKey('corrected_place')), findsNothing);

    // Chronology: the thread in time order, this event marked.
    await reveal(tester, find.byKey(const ValueKey('follow_topic_77')));
    expect(find.byKey(const ValueKey('thread_topic_77')), findsOneWidget);
    expect(find.text('American Revolutionary War'), findsOneWidget);
    expect(find.textContaining('3 events · 1 before, 1 after'), findsOneWidget);
    expect(find.byKey(const ValueKey('thread_line_345')), findsOneWidget);
    expect(find.byKey(const ValueKey('thread_line_32')), findsOneWidget);

    // Follow the story: Earlier / Later through the thread.
    await tester.tap(find.byKey(const ValueKey('follow_topic_77')));
    await tester.pumpAndSettle();
    expect(find.text('2 of 3'), findsOneWidget);
    expect(requests.lastWhere((r) => r['op'] == 'thread'), {'op': 'thread', 'kind': 'topic', 'id': 77, 'around': 37});
    await tester.tap(find.byKey(const ValueKey('thread_next')));
    await tester.pumpAndSettle();
    expect(find.text('3 of 3'), findsOneWidget);
    expect(requests.lastWhere((r) => r['op'] == 'event')['id'], 32);
    expect(tester.widget<TextButton>(find.byKey(const ValueKey('thread_next'))).onPressed, isNull,
        reason: 'the last event of the thread');
    await tester.tap(find.byKey(const ValueKey('thread_prev')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('thread_prev')));
    await tester.pumpAndSettle();
    expect(find.text('1 of 3'), findsOneWidget);
    expect(requests.lastWhere((r) => r['op'] == 'event')['id'], 345);
    await tester.pageBack();
    await tester.pumpAndSettle();

    // Readers' proposals: corrections and story links, Agree on others' only.
    await reveal(tester, find.byKey(const ValueKey('agree_61')));
    expect(find.text('Title: Battle of Trenton (corrected) · Letters'), findsOneWidget);
    expect(find.textContaining('Fatema S. · applied'), findsOneWidget);
    expect(find.text('Place: Princeton · United States (new)'), findsOneWidget);
    expect(find.text('Same story as: In 1811 (1811)'), findsOneWidget);
    expect(find.byKey(const ValueKey('agree_62')), findsNothing, reason: 'your own link');
    await tester.tap(find.byKey(const ValueKey('agree_61')));
    await tester.pumpAndSettle();
    expect(requests.firstWhere((r) => r['op'] == 'vote'), {'op': 'vote', 'engagement_id': 61, 'value': true});
  });

  testWidgets('a correction from the event page: the title needs a source', (tester) async {
    await tall(tester);
    await signIn();
    await tester.pumpWidget(MaterialApp(theme: buildAppTheme(), home: EventDetailPage(event: HistEvent.fromJson(base))));
    await tester.pumpAndSettle();
    await reveal(tester, find.byKey(const ValueKey('correct')));
    await tester.tap(find.byKey(const ValueKey('correct')));
    await tester.pumpAndSettle();
    // Unchanged title and no source: refused here before the server sees it.
    await tester.ensureVisible(find.byKey(const ValueKey('corr_save')));
    await tester.tap(find.byKey(const ValueKey('corr_save')));
    await tester.pumpAndSettle();
    expect(find.text('That is the title already'), findsOneWidget);
    expect(find.text('A source is required'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('corr_title')), 'Battle of Trenton');
    await tester.enterText(find.byKey(const ValueKey('source_title')), 'Washington’s letters');
    await tester.ensureVisible(find.byKey(const ValueKey('corr_save')));
    await tester.tap(find.byKey(const ValueKey('corr_save')));
    await tester.pumpAndSettle();
    final sent = (requests.lastWhere((q) => q['op'] == 'engage')['items'] as List).single as Map;
    expect((sent['kind'], sent['field'], sent['title'], sent['event_id']), ('correction', 'title', 'Battle of Trenton', 37));
    expect(sent['source'], {'title': 'Washington’s letters'});
    expect(find.text('Correction saved · +5 points'), findsOneWidget);
    // One correction per field: the local key follows the field.
    expect((await DBHelper.instance.mine(37)).keys, contains('37:correction:title'));
  });

  testWidgets('a missing place: Add the place picks one from the search', (tester) async {
    await tall(tester);
    await signIn();
    await tester.pumpWidget(
        MaterialApp(theme: buildAppTheme(), home: EventDetailPage(event: HistEvent.fromJson(placeless))));
    await tester.pumpAndSettle();
    expect(find.textContaining('Know where it happened?'), findsOneWidget);
    await reveal(tester, find.byKey(const ValueKey('add_place')));
    await tester.tap(find.byKey(const ValueKey('add_place')));
    await tester.pumpAndSettle();
    // Saving with nothing picked asks for a pick.
    await tester.ensureVisible(find.byKey(const ValueKey('corr_save')));
    await tester.tap(find.byKey(const ValueKey('corr_save')));
    await tester.pumpAndSettle();
    expect(find.text('Pick a place from the search, or suggest a new one'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('place_query')), 'Rome');
    await tester.tap(find.byKey(const ValueKey('place_search')));
    await tester.pumpAndSettle();
    expect(requests.lastWhere((r) => r['op'] == 'places')['q'], 'Rome');
    await tester.tap(find.byKey(const ValueKey('place_pick_900')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('place_picked')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('corr_save')));
    await tester.tap(find.byKey(const ValueKey('corr_save')));
    await tester.pumpAndSettle();
    final sent = (requests.lastWhere((q) => q['op'] == 'engage')['items'] as List).single as Map;
    expect((sent['kind'], sent['field']), ('correction', 'place'));
    expect(sent['place'], {'id': 900});
    expect(sent.containsKey('source'), isFalse);
    expect(find.text('Place saved · +5 points'), findsOneWidget);
  });

  testWidgets('a place nobody has entered yet: suggest a new one', (tester) async {
    await tall(tester);
    await signIn();
    await tester.pumpWidget(
        MaterialApp(theme: buildAppTheme(), home: EventDetailPage(event: HistEvent.fromJson(placeless))));
    await tester.pumpAndSettle();
    await reveal(tester, find.byKey(const ValueKey('add_place')));
    await tester.tap(find.byKey(const ValueKey('add_place')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('place_query')), 'Mahdia');
    await tester.tap(find.byKey(const ValueKey('place_search')));
    await tester.pumpAndSettle();
    expect(find.text('Nothing found in Jadavil.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('place_new')));
    await tester.pumpAndSettle();
    expect(tester.widget<TextFormField>(find.byKey(const ValueKey('corr_place'))).controller!.text, 'Mahdia',
        reason: 'the search words carry over');
    await tester.enterText(find.byKey(const ValueKey('corr_country')), 'Tunisia');
    await tester.ensureVisible(find.byKey(const ValueKey('corr_save')));
    await tester.tap(find.byKey(const ValueKey('corr_save')));
    await tester.pumpAndSettle();
    final sent = (requests.lastWhere((q) => q['op'] == 'engage')['items'] as List).single as Map;
    expect(sent['place'], {'name': 'Mahdia', 'country': 'Tunisia'});
  });

  testWidgets('add a person: pick from the search, or suggest someone new', (tester) async {
    await tall(tester);
    await signIn();
    await tester.pumpWidget(MaterialApp(theme: buildAppTheme(), home: EventDetailPage(event: HistEvent.fromJson(base))));
    await tester.pumpAndSettle();
    await reveal(tester, find.byKey(const ValueKey('add_person')));
    await tester.tap(find.byKey(const ValueKey('add_person')));
    await tester.pumpAndSettle();
    expect(find.text('Add a person'), findsWidgets);
    await tester.enterText(find.byKey(const ValueKey('person_query')), 'muizz');
    await tester.tap(find.byKey(const ValueKey('person_search')));
    await tester.pumpAndSettle();
    expect(find.text('Fatimid caliph · 7 events'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('person_pick_41')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('corr_save')));
    await tester.tap(find.byKey(const ValueKey('corr_save')));
    await tester.pumpAndSettle();
    var sent = (requests.lastWhere((q) => q['op'] == 'engage')['items'] as List).single as Map;
    expect((sent['kind'], sent['field']), ('correction', 'person'));
    expect(sent['person'], {'id': 41});
    expect(sent.containsKey('source'), isFalse, reason: 'a source is optional');
    expect(find.text('Person saved · +5 points'), findsOneWidget);

    // Someone not in Jadavil yet.
    await reveal(tester, find.byKey(const ValueKey('add_person')));
    await tester.tap(find.byKey(const ValueKey('add_person')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('person_query')), 'Jawhar');
    await tester.tap(find.byKey(const ValueKey('person_search')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('person_new')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('corr_person')), 'Jawhar al-Siqilli');
    await tester.enterText(find.byKey(const ValueKey('corr_person_desc')), 'Fatimid general');
    await tester.ensureVisible(find.byKey(const ValueKey('corr_save')));
    await tester.tap(find.byKey(const ValueKey('corr_save')));
    await tester.pumpAndSettle();
    sent = (requests.lastWhere((q) => q['op'] == 'engage')['items'] as List).single as Map;
    expect(sent['person'], {'name': 'Jawhar al-Siqilli', 'description': 'Fatimid general'});
    // One local row per person.
    expect((await DBHelper.instance.mine(37)).keys,
        containsAll(['37:correction:person:41', '37:correction:person:n:jawhar al-siqilli']));
  });

  testWidgets('your own open proposals: edit fixes them in place, withdraw takes them back', (tester) async {
    await tall(tester);
    await signIn();
    extraCorrections = [
      {'id': 70, 'field': 'person', 'value': {'name': 'Jawhar al-Siqqili'}, 'author': 'Plain', 'mine': true,
       'my_vote': null, 'support': 1.3, 'needed': 3.0, 'applied': false, 'decision': null},
      {'id': 71, 'field': 'title', 'value': {'title': 'Mine, applied'}, 'author': 'Plain', 'mine': true,
       'my_vote': null, 'support': 5.0, 'needed': 3.0, 'applied': true, 'decision': null},
    ];
    await tester.pumpWidget(MaterialApp(theme: buildAppTheme(), home: EventDetailPage(event: HistEvent.fromJson(base))));
    await tester.pumpAndSettle();
    await reveal(tester, find.byKey(const ValueKey('edit_70')));
    expect(find.byKey(const ValueKey('withdraw_70')), findsOneWidget);
    expect(find.byKey(const ValueKey('edit_71')), findsNothing, reason: 'in force: only the editors change it');
    expect(find.byKey(const ValueKey('withdraw_71')), findsNothing);
    expect(find.byKey(const ValueKey('edit_60')), findsNothing, reason: 'not yours');
    expect(find.byKey(const ValueKey('withdraw_62')), findsOneWidget, reason: 'your story link, not shown yet');
    expect(find.byKey(const ValueKey('edit_62')), findsNothing, reason: 'a link is withdrawn, not edited');

    await tester.tap(find.byKey(const ValueKey('edit_70')));
    await tester.pumpAndSettle();
    expect(find.text('Edit your proposal'), findsOneWidget);
    final name = find.byKey(const ValueKey('corr_person'));
    expect(tester.widget<TextFormField>(name).controller!.text, 'Jawhar al-Siqqili');
    await tester.enterText(name, 'Jawhar al-Siqilli');
    await tester.ensureVisible(find.byKey(const ValueKey('corr_save')));
    await tester.tap(find.byKey(const ValueKey('corr_save')));
    await tester.pumpAndSettle();
    final sent = (requests.lastWhere((q) => q['op'] == 'engage')['items'] as List).single as Map;
    expect((sent['field'], sent['replaces']), ('person', 70));
    expect(sent['person'], {'name': 'Jawhar al-Siqilli'});
    expect(find.text('Change saved'), findsOneWidget, reason: 'a fix earns nothing new');

    await reveal(tester, find.byKey(const ValueKey('withdraw_70')));
    await tester.tap(find.byKey(const ValueKey('withdraw_70')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('withdraw_confirm')));
    await tester.pumpAndSettle();
    expect(requests.lastWhere((q) => q['op'] == 'withdraw'), {'op': 'withdraw', 'engagement_id': 70});
    expect(find.text('Withdrawn'), findsOneWidget);
  });

  testWidgets('same story: pick several from the same day and the same book', (tester) async {
    await tall(tester);
    await signIn();
    bookThreads = [
      {'kind': 'source', 'id': 5, 'title': 'Uyun al-Akhbar', 'total': 4, 'position': 0, 'offset': 0,
       'events': [item(37, 'Battle of Trenton (corrected)', 1776)]},
    ];
    await tester.pumpWidget(MaterialApp(theme: buildAppTheme(), home: EventDetailPage(event: HistEvent.fromJson(base))));
    await tester.pumpAndSettle();
    await reveal(tester, find.byKey(const ValueKey('link_story')));
    await tester.tap(find.byKey(const ValueKey('link_story')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('link_tab_same')));
    await tester.pumpAndSettle();
    expect(find.text('Same day'), findsOneWidget, reason: 'a day-precise event looks at days');
    await tester.tap(find.byKey(const ValueKey('link_pick_50')));
    await tester.tap(find.byKey(const ValueKey('link_pick_51')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('link_tab_book')));
    await tester.pumpAndSettle();
    expect(requests.lastWhere((q) => q['op'] == 'thread'), containsPair('around', 37));
    expect(find.textContaining('This event'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('link_pick_52')));
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('link_unpick_51')));
    await tester.tap(find.byKey(const ValueKey('link_unpick_51')));
    await tester.pump();
    expect(find.text('2 picked'), findsOneWidget, reason: 'picks are kept across tabs, and can be taken off');
    await tester.ensureVisible(find.byKey(const ValueKey('link_save')));
    await tester.tap(find.byKey(const ValueKey('link_save')));
    await tester.pumpAndSettle();
    final sent = [
      for (final q in requests.where((q) => q['op'] == 'engage'))
        for (final it in q['items'] as List)
          if ((it as Map)['kind'] == 'link') it['target_id'],
    ];
    expect(sent.toSet(), {50, 52});
    expect(find.textContaining('2 story links saved'), findsOneWidget);
  });

  testWidgets('people readers added say so', (tester) async {
    await tall(tester);
    final withAdded = {
      ...base,
      'people': [
        {'id': 41, 'name': 'Al-Muizz', 'description': 'Fatimid caliph',
         'added': {'sources': [{'title': 'Itti\'az'}], 'support': 3.4, 'by_admin': false}},
      ],
    };
    served = withAdded;
    final e = HistEvent.fromJson(withAdded);
    expect(e.people.single.added!.support, 3.4);
    expect(HistEvent.fromJson(jsonDecode(jsonEncode(e.toJson())) as Map<String, dynamic>).people.single.added, isNotNull);
    await tester.pumpWidget(MaterialApp(theme: buildAppTheme(), home: EventDetailPage(event: e)));
    await tester.pumpAndSettle();
    expect(find.text('Fatimid caliph · added by readers · source: Itti\'az'), findsOneWidget);
  });

  testWidgets('My contributions shows the editors\' points for contributed data', (tester) async {
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await signIn();
    contributions = {
      'items': [],
      'more': false,
      'totals': {},
      'grants': [
        {'id': 1, 'points': 250, 'note': 'The Ramadaniyya index sheet', 'created_at': '2026-12-30T10:00:00Z'},
      ],
      'grants_total': 250,
    };
    await tester.pumpWidget(MaterialApp(theme: buildAppTheme(), home: const MyContributionsPage()));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('grants')), findsOneWidget);
    expect(find.text('From the editors · +250 points'), findsOneWidget);
    expect(find.textContaining('The Ramadaniyya index sheet'), findsOneWidget);
    expect(find.byKey(const ValueKey('filter_verdict')), findsNothing, reason: 'older kinds only when the reader has some');
    expect(find.byKey(const ValueKey('filter_correction')), findsOneWidget);
  });
}
