import 'package:flutter_test/flutter_test.dart';

import 'package:jadavil/models/event.dart';
import 'package:jadavil/personal/our_story.dart';
import 'package:jadavil/personal/personal_rank.dart';

import 'event_model_test.dart' show loadTodayFixture;

HistEvent ev(String title, {int id = 1, double relevance = 0.5, String? place, String? country}) => HistEvent.fromJson({
      ...loadTodayFixture().first,
      'id': id,
      'title': title,
      'summary': title,
      'selected': false,
      'relevance': relevance,
      'people': <Object>[],
      'place': place == null ? null : {'id': id, 'name': place, 'country': country, 'precision': 'city'},
    });

void main() {
  test('the nearer to the story, the closer', () {
    final fatimid = storyCloseness(ev('The Fatimid general Jawhar enters Fustat', place: 'Cairo', country: 'Egypt'));
    final mughal = storyCloseness(ev('Babur founds the Mughal Empire'));
    final trade = storyCloseness(ev('Vasco da Gama reaches Calicut'));
    final bombay = storyCloseness(ev('A storm strikes Bombay'));
    expect(fatimid, closeTo(0.85, 1e-9));
    expect([fatimid > mughal, mughal > trade, trade > bombay, bombay > 0], everyElement(isTrue));
    expect(storyCloseness(ev('Babe Ruth is sold to the Yankees', place: 'Boston', country: 'United States')), 0);
  });

  test('any apostrophe will do', () {
    expect(storyCloseness(ev('An Isma’ili state')), storyCloseness(ev("An Isma'ili state")));
  });

  test('names found elsewhere count only in the lands', () {
    expect(storyCloseness(ev('A fire', place: 'Medina', country: 'United States')), 0);
    expect(storyCloseness(ev('A fire', place: 'Cairo', country: 'United States')), 0);
    expect(storyCloseness(ev('A fire', place: 'Surat', country: 'India')), closeTo(0.30, 1e-9));
    expect(storyCloseness(ev('A fire', place: 'Chennai', country: 'India')), closeTo(0.05, 1e-9));
  });

  test("today's violence is not the story; a saint's day is not for its city", () {
    final base = ev('Islamic Group hijackers seize a plane').toJson();
    HistEvent at(int year) => HistEvent.fromJson({...base, 'date': {...(base['date'] as Map).cast<String, dynamic>(), 'year': year}});
    expect(storyCloseness(at(1994)), 0);
    expect(storyCloseness(at(1094)), greaterThan(0));
    expect(storyCloseness(HistEvent.fromJson({...ev('Saint of Jerusalem').toJson(), 'category': 'observance'})), 0);
  });

  test('a birthplace is not closeness', () {
    final cairo = ev('Birth of an author', place: 'Cairo', country: 'Egypt').toJson();
    expect(storyCloseness(HistEvent.fromJson({...cairo, 'category': 'birth'})), 0);
    expect(storyCloseness(HistEvent.fromJson({...cairo, 'category': 'death'})), closeTo(0.30, 1e-9));
  });

  test('closeness lifts an event in the personal ranking', () {
    final a = ev('Saladin takes the city', id: 1, relevance: 0.5);
    final b = ev('An opera premieres', id: 2, relevance: 0.7);
    expect(personalTop([b, a], ReaderProfile()).map((e) => e.id), [1, 2]);
  });
}
