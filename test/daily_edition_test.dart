import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/models/event.dart';
import 'package:jadavil/personal/daily_edition.dart';
import 'package:jadavil/personal/life_field.dart';
import 'package:jadavil/personal/personal_rank.dart';

import 'event_model_test.dart' show loadTodayFixture;

HistEvent ev(int id, {String category = 'event', double relevance = 0.5, String section = 'general', String? who}) =>
    HistEvent.fromJson({
      ...loadTodayFixture().first,
      'id': id,
      'category': category,
      'section': section,
      'selected': false,
      'relevance': relevance,
      'place': null,
      'people': [
        if (who != null) {'id': id, 'name': 'Person $id', 'role': 'subject', 'description': who},
      ],
    });

void main() {
  test('what a person is known for', () {
    expect(lifeFieldOf('American baseball player (1914–1999)'), LifeField.sport);
    expect(lifeFieldOf('French footballer (born 2005)'), LifeField.sport);
    expect(lifeFieldOf('American actress'), LifeField.screen);
    expect(lifeFieldOf('English singer-songwriter'), LifeField.music);
    expect(lifeFieldOf('American politician in Virginia (1762–1811)'), LifeField.politics);
    expect(lifeFieldOf('President of East Timor (2007–2012; since 2022)'), LifeField.ruler);
    expect(lifeFieldOf('Head of the Catholic Church from 259 to 268'), LifeField.faith);
    expect(lifeFieldOf('Persian mathematician and poet'), LifeField.science);
    expect(lifeFieldOf('Prime Minister of India'), LifeField.ruler);
    expect(lifeFieldOf(null), LifeField.other);
  });

  test('only the best known lives of the day stay; everyday fields need more fame', () {
    final events = [
      for (var i = 0; i < 20; i++)
        ev(i, category: 'birth', relevance: 1 - i / 100, who: i.isEven ? 'Spanish footballer' : 'Arab astronomer'),
      ev(50, category: 'birth', relevance: 0, section: 'fatimid', who: 'Spanish footballer'),
      ev(51, category: 'death', relevance: 0, who: 'Spanish footballer'),
      ev(52, relevance: 0),
    ];
    final minor = minorLives(events, ReaderProfile());
    expect({for (final e in events) if (!minor.contains(e.id)) e.id}, {0, 1, 2, 3, 5, 7, 9, 50, 51, 52});
  });

  test('a field the reader follows is kept', () {
    final marked = [for (var i = 90; i < 92; i++) ev(i, who: 'Indian cricketer')];
    final p = ReaderProfile.build(marks: {90: 5, 91: 5}, markedEvents: marked);
    final events = [
      for (var i = 0; i < 12; i++) ev(i, category: 'birth', relevance: 0.9, who: 'German actor'),
      ev(20, category: 'birth', relevance: 0.1, who: 'Pakistani cricketer'),
    ];
    expect(minorLives(events, ReaderProfile()), contains(20));
    expect(minorLives(events, p), isNot(contains(20)));
  });

  test('a life close to our story is kept, a footballer is not', () {
    final events = [
      for (var i = 0; i < 12; i++) ev(i, category: 'birth', relevance: 0.9, who: 'German chemist'),
      ev(20, category: 'birth', relevance: 0.1, who: 'Fatimid caliph from 1021 to 1036'),
      ev(21, category: 'birth', relevance: 0.1, who: 'Footballer from Cairo'),
    ];
    expect(minorLives(events, ReaderProfile()), {10, 11, 21});
  });

  test('the edition is twenty general events, best first, without minor lives', () {
    final events = [
      for (var i = 0; i < 30; i++) ev(i, relevance: i / 100),
      ev(99, relevance: 1, section: 'fatimid'),
    ];
    expect(pickEdition(events, ReaderProfile(), minor: {29}), [for (var i = 28; i > 8; i--) i]);
    expect(pickEdition(events, ReaderProfile(), marks: {29: 1}).contains(29), isFalse);
    expect(pickEdition([ev(1), ev(2)], ReaderProfile(), minor: {2}), [1, 2], reason: 'a thin day is filled up');
  });

  test('a picked edition is remembered, the last fourteen days of them', () async {
    SharedPreferences.setMockInitialValues({});
    const store = EditionStore();
    expect(await store.read('d0'), isNull);
    for (var i = 0; i < 15; i++) {
      await store.write('d$i', [i, 7]);
    }
    expect(await store.read('d0'), isNull);
    expect(await store.read('d14'), [14, 7]);
  });
}
