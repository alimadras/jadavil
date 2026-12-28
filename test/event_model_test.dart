import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:jadavil/calendar/date_format.dart';
import 'package:jadavil/models/event.dart';

/// test/fixtures/today_12-26.json is a real `today` answer from
/// tools/jadavil_api.php (26 December fixture data, promoted).
List<Map<String, dynamic>> loadTodayFixture() {
  final j = jsonDecode(File('test/fixtures/today_12-26.json').readAsStringSync()) as Map;
  return [for (final e in j['events'] as List) (e as Map).cast<String, dynamic>()];
}

void main() {
  final raw = loadTodayFixture();
  final events = raw.map(HistEvent.fromJson).toList();
  HistEvent trenton() => events.firstWhere((e) => e.summary.contains('Trenton'));

  test('parses the server payload', () {
    final t = trenton();
    expect(t.category, EventCategory.event);
    expect(t.status, EventStatus.verified);
    expect(t.date.jdn, 2370091);
    expect(t.date.yearLabel, '1776');
    expect(t.date.precision, DatePrecision.day);
    expect([t.date.hijri!.y, t.date.hijri!.m, t.date.hijri!.d], [1190, 11, 16]);
    expect(t.place!.country, 'United States');
    expect(t.people.map((p) => p.name), contains('George Washington'));
    expect(t.attributionSource!.license, 'CC BY-SA 4.0');
    expect(t.sources.any((s) => s.kind == 'citation:book' && s.isbn != null), isTrue);
  });

  test('observances are recurring with no year', () {
    final o = events.firstWhere((e) => e.category == EventCategory.observance);
    expect(o.date.recurring, isTrue);
    expect(o.date.jdn, isNull);
    expect(o.date.yearLabel, isNull);
  });

  test('round-trips through toJson (the local cache format)', () {
    for (final e in events) {
      final again = HistEvent.fromJson(
          (jsonDecode(jsonEncode(e.toJson())) as Map).cast<String, dynamic>());
      expect(jsonEncode(again.toJson()), jsonEncode(e.toJson()));
    }
  });

  test('BCE years and approximate precision', () {
    final d = EventDate.fromJson({
      'year': -43, 'display_year': -44, 'month': 3, 'day': 15,
      'precision': 'approximate', 'recurring': false, 'jdn': 1705426,
      'hijri': {'y': -685, 'm': 3, 'd': 25},
    });
    expect(d.yearLabel, 'c. 44 BCE');
  });

  test('extraSummary hides a summary that repeats the title', () {
    final e = HistEvent.fromJson({
      ...raw.first,
      'title': 'A thing happens',
      'summary': 'A thing happens.',
    });
    expect(e.extraSummary, isNull);
    final b = events.firstWhere((e) => e.category == EventCategory.birth);
    expect(b.extraSummary, isNotNull); // "Birth of X" vs "X, Timorese politician"
  });

  test('place label does not repeat names', () {
    const p = Place(id: 1, name: 'France', country: 'France', precision: 'country');
    expect(p.label, 'France');
  });
}
