import 'package:flutter_test/flutter_test.dart';

import 'package:jadavil/data/countries.dart';
import 'package:jadavil/models/event.dart';
import 'package:jadavil/personal/personal_rank.dart';

import 'event_model_test.dart' show loadTodayFixture;

HistEvent ev(int id,
    {double relevance = 0.5,
    String? country,
    String? region,
    List<String> people = const [],
    int sources = 1,
    String section = 'general',
    bool selected = false}) {
  final base = loadTodayFixture().first;
  return HistEvent.fromJson({
    ...base,
    'id': id,
    'title': 'Event $id',
    'section': section,
    'selected': selected,
    'relevance': relevance,
    'place': country == null
        ? null
        : {'id': id, 'name': 'Town $id', 'country': country, 'region': region, 'precision': 'city'},
    'people': [for (final (i, p) in people.indexed) {'id': id * 10 + i, 'name': p}],
    'sources': [for (var i = 0; i < sources; i++) {'kind': 'book', 'title': 'Book $id-$i'}],
  });
}

void main() {
  test('with no marks the community relevance decides', () {
    final p = ReaderProfile();
    final top = personalTop([ev(1, relevance: 0.2), ev(2, relevance: 0.9), ev(3, relevance: 0.5)], p);
    expect(top.map((e) => e.id), [2, 3, 1]);
  });

  test('people and places the reader found interesting rise; not interesting sink', () {
    final marked = [
      ev(10, country: 'Egypt', region: 'Africa', people: ['al-Mustansir']),
      ev(11, country: 'France', region: 'Europe', people: ['Napoleon']),
    ];
    final p = ReaderProfile.build(marks: {10: 5, 11: 1}, markedEvents: marked);
    final cairo = ev(1, relevance: 0.4, country: 'Egypt', region: 'Africa', people: ['al-Mustansir']);
    final paris = ev(2, relevance: 0.6, country: 'France', region: 'Europe', people: ['Napoleon']);
    final plain = ev(3, relevance: 0.5);
    expect(personalTop([paris, plain, cairo], p).map((e) => e.id), [1, 3, 2]);
  });

  test("the reader's country, then region, counts", () {
    final p = ReaderProfile(homeCountry: 'India', homeRegion: 'Asia');
    final india = ev(1, relevance: 0.4, country: 'India', region: 'Asia');
    final china = ev(2, relevance: 0.4, country: "People's Republic of China", region: 'Asia');
    final peru = ev(3, relevance: 0.45, country: 'Peru', region: 'South America');
    expect(personalTop([peru, china, india], p).map((e) => e.id), [1, 2, 3]);
    expect(kCountriesByIso['IN'], ('India', 'Asia'));
  });

  test('better sourced events rank higher; a card marked not interesting sinks', () {
    final p = ReaderProfile();
    final a = ev(1, relevance: 0.5, sources: 5);
    final b = ev(2, relevance: 0.5, sources: 1);
    expect(personalTop([b, a], p).map((e) => e.id), [1, 2]);
    expect(personalTop([b, a], p, marks: {1: 1}).map((e) => e.id), [2, 1]);
  });

  test('every Fatimid event comes first and is never cut', () {
    final p = ReaderProfile();
    final events = [
      for (var i = 0; i < 30; i++) ev(i + 1, relevance: 0.9),
      for (var i = 0; i < 25; i++) ev(100 + i, relevance: 0.01, section: 'fatimid'),
    ];
    final top = personalTop(events, p, count: 20);
    expect(top.length, 45);
    expect(top.take(25).every((e) => e.section == 'fatimid'), isTrue);
    expect(personalTop(events, p, except: 100).length, 44, reason: 'not the card in view');
  });

  test('Wikipedia is not a taste', () {
    final w = HistEvent.fromJson({
      ...loadTodayFixture().first,
      'sources': [
        {'kind': 'wikipedia', 'title': 'December 26'},
      ],
    });
    expect(featuresOf(w).where((f) => f.startsWith('source:')), isEmpty);
  });
}
