import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:jadavil/calendar/date_format.dart';
import 'package:jadavil/calendar/hijri.dart';

/// Shared vectors: keep in step with tools/parser/tests (Python port).
void main() {
  const cal = HijriCalendar.misri;

  group('Western <-> JDN', () {
    test('J2000 epoch', () {
      expect(gregorianToJdn(2000, 1, 1), 2451545);
      expect(jdnToGregorian(2451545), const WesternDate(2000, 1, 1));
    });

    test('1582 cutover: 4 Oct Julian is followed by 15 Oct Gregorian', () {
      expect(westernToJdn(1582, 10, 4), 2299160);
      expect(westernToJdn(1582, 10, 15), 2299161);
      expect(jdnToWestern(2299160), const WesternDate(1582, 10, 4));
      expect(jdnToWestern(2299161), const WesternDate(1582, 10, 15));
    });

    test('Julian epoch of the Hijra: 15/16 July 622', () {
      expect(westernToJdn(622, 7, 15), 1948439);
      expect(westernToJdn(622, 7, 16), 1948440);
    });

    test('BCE round trip (astronomical numbering)', () {
      // 15 March 44 BCE = astronomical year -43.
      final j = westernToJdn(-43, 3, 15);
      expect(jdnToWestern(j), const WesternDate(-43, 3, 15));
      expect(jdnToWestern(j).displayYear, 44);
    });

    test('round trip over a wide range', () {
      for (var j = 1000000; j < 2600000; j += 997) {
        final w = jdnToWestern(j);
        expect(westernToJdn(w.year, w.month, w.day), j, reason: '$w');
      }
    });
  });

  group('Misri Hijri', () {
    test('1 Muharram 1 AH is the astronomical epoch', () {
      expect(cal.toJdn(1, 1, 1), 1948439);
      expect(cal.fromJdn(1948439), const HijriDate(1, 1, 1));
    });

    test('1 Shawwal 1445 = 9 April 2024', () {
      expect(cal.toJdn(1445, 10, 1), gregorianToJdn(2024, 4, 9));
    });

    test('1 Muharram 1446 = 7 July 2024', () {
      expect(cal.toJdn(1446, 1, 1), gregorianToJdn(2024, 7, 7));
      expect(cal.fromJdn(gregorianToJdn(2024, 7, 7)),
          const HijriDate(1446, 1, 1));
    });

    test('leap years follow the Misri pattern', () {
      final leaps = [for (var y = 1; y <= 30; y++) if (cal.isLeap(y)) y];
      expect(leaps, [2, 5, 8, 10, 13, 16, 19, 21, 24, 27, 29]);
      // 1442 is cycle position 2 (leap): Zilhaj has 30 days. 1446 is position 6.
      expect(cal.monthLength(1442, 12), 30);
      expect(cal.monthLength(1446, 12), 29);
    });

    test('30-year cycle has 10631 days', () {
      expect(cal.toJdn(31, 1, 1) - cal.toJdn(1, 1, 1), 10631);
    });

    test('round trip across and before the Hijra', () {
      for (var j = 1700000; j < 2600000; j += 131) {
        final h = cal.fromJdn(j);
        expect(cal.toJdn(h.year, h.month, h.day), j, reason: '$h');
        expect(h.day, inInclusiveRange(1, cal.monthLength(h.year, h.month)));
      }
    });

    test('adjustment shifts by whole days', () {
      final plus1 = cal.withAdjust(1);
      final j = gregorianToJdn(2024, 7, 7);
      expect(plus1.fromJdn(j), const HijriDate(1446, 1, 2));
      expect(plus1.toJdn(1446, 1, 2), j);
    });
  });

  group('shared vectors (test/fixtures/calendar_vectors.json)', () {
    final vectors = jsonDecode(
            File('test/fixtures/calendar_vectors.json').readAsStringSync())
        as Map<String, dynamic>;

    test('western', () {
      for (final v in (vectors['western'] as List).cast<Map>()) {
        final jdn = v['jdn'] as int;
        expect(westernToJdn(v['y'] as int, v['m'] as int, v['d'] as int), jdn,
            reason: '$v');
        expect(jdnToWestern(jdn),
            WesternDate(v['y'] as int, v['m'] as int, v['d'] as int));
      }
    });

    test('hijri misri', () {
      for (final v in (vectors['hijri_misri'] as List).cast<Map>()) {
        final jdn = v['jdn'] as int;
        expect(cal.toJdn(v['y'] as int, v['m'] as int, v['d'] as int), jdn,
            reason: '$v');
        expect(cal.fromJdn(jdn),
            HijriDate(v['y'] as int, v['m'] as int, v['d'] as int));
      }
    });
  });

  group('formatting', () {
    test('western precision + BCE', () {
      expect(formatWestern(const WesternDate(1095, 11, 27)),
          '27 November 1095');
      expect(
          formatWestern(const WesternDate(-43, 3, 15),
              precision: DatePrecision.year),
          '44 BCE');
      expect(
          formatWestern(const WesternDate(970, 1, 1),
              precision: DatePrecision.approximate),
          'c. 970');
    });

    test('hijri + before Hijra', () {
      expect(formatHijri(const HijriDate(1446, 1, 1)),
          '1 Moharram al-Haraam 1446 AH');
      expect(
          formatHijri(const HijriDate(0, 5, 3), precision: DatePrecision.year),
          '1 BH');
    });
  });
}
