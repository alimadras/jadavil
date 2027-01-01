import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/calendar/hijri.dart';
import 'package:jadavil/data/imam_reigns.dart';
import 'package:jadavil/models/event.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/meanwhile_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/timeline/timeline_item.dart';
import 'package:jadavil/widgets/meanwhile_strip.dart';

import 'event_model_test.dart' show loadTodayFixture;

final _day = westernToJdn(1068, 6, 1);

Map<String, dynamic> row(int id, int year,
        {double relevance = 0.5, String category = 'event', String? country, String section = 'general'}) =>
    {
      'id': id,
      'category': category,
      'title': 'World event $id',
      'jdn': westernToJdn(year, 6, 1),
      'year': year,
      'precision': 'day',
      'relevance': relevance,
      'section': section,
      'place': country == null ? null : {'name': country, 'country': country, 'region': null},
    };

HistEvent event({String section = 'fatimid'}) {
  final base = loadTodayFixture().first;
  return HistEvent.fromJson({
    ...base,
    'id': 77,
    'section': section,
    'date': {...(base['date'] as Map).cast<String, dynamic>(), 'year': 1068, 'display_year': 1068, 'jdn': _day},
  });
}

void main() {
  late List<Map<String, dynamic>> requests;
  late List<Map<String, dynamic>> Function(Map<String, dynamic>) answer;
  var down = false;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DBHelper.instance.useMemoryForTest();
    MeanwhileService.instance.resetForTest();
    requests = [];
    down = false;
    answer = (_) => [for (var i = 1; i <= 4; i++) row(i, 1064 + i)];
    SyncService.instance.apiKeyOverride = 'test-key';
    SyncService.instance.client = MockClient((req) async {
      if (down) throw http.ClientException('down');
      final b = (jsonDecode(req.body) as Map).cast<String, dynamic>();
      requests.add(b);
      return http.Response(jsonEncode({'ok': true, 'items': answer(b), 'more': false}), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });
  });

  tearDown(() => SyncService.instance.apiKeyOverride = null);

  List<int> pick(List<Map<String, dynamic>> rows) =>
      [for (final i in pickMeanwhile(rows.map(TimelineItem.fromJson), _day)) i.id];

  test('near and well known first, shown through time', () {
    expect(pick([for (var i = 0; i < 10; i++) row(i, 1068, relevance: i / 10)]), [4, 5, 6, 7, 8, 9]);
    expect(pick([row(1, 1070), row(2, 1066)]), [2, 1]);
    expect(pick([row(9, 1068, section: 'fatimid'), row(8, 1068, category: 'observance')]), isEmpty);
  });

  test('no country, and no births, crowd out the rest', () {
    expect(pick([for (var i = 0; i < 5; i++) row(i, 1068, relevance: 0.9, country: 'France'), row(9, 1068)]), [0, 1, 9]);
    expect(pick([for (var i = 0; i < 5; i++) row(i, 1068, relevance: 0.9, category: 'birth'), row(9, 1068)]), [0, 1, 9]);
  });

  test('one telling of a story, and no Fatimi history', () {
    Map<String, dynamic> titled(int id, String title) => {...row(id, 1068, relevance: 1 - id / 100), 'title': title};
    expect(
        pick([
          titled(1, 'William the Conqueror lands in England, beginning the Norman conquest'),
          titled(2, 'The Norman conquest of England begins with the Battle of Hastings'),
          titled(3, 'The Seljuq Turks defeat the Byzantine army at the Battle of Manzikert'),
          titled(4, 'The Fatimid general Jawhar leads the Friday prayer in Fustat'),
        ]),
        [1, 3]);
  });

  test('the Imam of the time, never guessed in a year of succession', () {
    expect(imamTimeLabel(1068), 'In the time of Imam al-Mustansir (1036–1094)');
    for (final y in [null, 908, 1036, 1094, 1130, 1200]) {
      expect(imamTimeLabel(y), isNull, reason: '$y');
    }
  });

  test('how far apart', () {
    expect(yearsApart(1068, 1068), 'same year');
    expect(yearsApart(1068, 1066), '2 years earlier');
    expect(yearsApart(1068, 1069), '1 year later');
    expect(yearsApart(null, 1069), isNull);
  });

  test('asks once for general events; wider when few; again after being offline', () async {
    down = true;
    expect(await MeanwhileService.instance.around(_day), isEmpty);
    down = false;
    answer = (b) => (b['end_jdn'] as int) - _day > 3000 ? [row(1, 1055), row(2, 1080)] : [row(2, 1070)];
    expect([for (final i in await MeanwhileService.instance.around(_day)) i.id], [1, 2]);
    expect(requests.length, 2);
    expect(requests.every((r) => (r['sections'] as List).single == 'general'), isTrue);
    await MeanwhileService.instance.around(_day);
    expect(requests.length, 2, reason: 'remembered');
  });

  testWidgets('beside a Fatimi event only', (tester) async {
    Widget app(HistEvent e) => MaterialApp(theme: buildAppTheme(), home: Scaffold(body: MeanwhileStrip(event: e)));
    await tester.pumpWidget(app(event()));
    await tester.pumpAndSettle();
    expect(find.text('MEANWHILE IN THE WORLD'), findsOneWidget);
    expect(find.text('In the time of Imam al-Mustansir (1036–1094)'), findsOneWidget);
    expect(find.text('1066 · 2 years earlier'), findsOneWidget);
    expect(find.byKey(const ValueKey('meanwhile_2')), findsOneWidget);

    await tester.pumpWidget(app(event(section: 'general')));
    await tester.pumpAndSettle();
    expect(find.text('MEANWHILE IN THE WORLD'), findsNothing);
  });
}
