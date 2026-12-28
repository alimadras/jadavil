/// Calendar arithmetic for Jadavil. Pure Dart, no Flutter imports, so it is
/// unit-testable and mirrors `tools/parser/hijri.py` one-to-one (shared test
/// vectors in `test/hijri_test.dart`).
///
/// Every date in the app is anchored on a **Julian Day Number** (JDN, an
/// integer day count). Western and Hijri dates are both views of a JDN, so
/// BCE dates, pre-Hijra dates and both calendars share one sortable axis.
///
/// Western dates follow the historical convention: **Julian calendar before
/// 15 October 1582, Gregorian from then on** (that is how Wikipedia and most
/// sources record old dates). Years use astronomical numbering internally
/// (1 BCE = 0, 2 BCE = -1).
///
/// Hijri dates use the **tabular (arithmetic) Islamic calendar**. The default
/// is the Misri / Fatimid variant (leap-year pattern type III + astronomical
/// Thursday epoch), which the Dawoodi Bohra calendar follows: it yields
/// 1 Shawwal 1445 = 9 April 2024 and 1 Muharram 1446 = 7 July 2024.
library;

/// Leap-year pattern within the 30-year cycle.
enum HijriLeapPattern {
  /// Type I: 2,5,7,10,13,15,18,21,24,26,29.
  typeI({2, 5, 7, 10, 13, 15, 18, 21, 24, 26, 29}),

  /// Type II ("Kuwaiti"): 2,5,7,10,13,16,18,21,24,26,29.
  typeII({2, 5, 7, 10, 13, 16, 18, 21, 24, 26, 29}),

  /// Type III (Misri / Fatimid): 2,5,8,10,13,16,19,21,24,27,29.
  misri({2, 5, 8, 10, 13, 16, 19, 21, 24, 27, 29}),

  /// Type IV (Habash al-Hasib): 2,5,8,11,13,16,19,21,24,27,30.
  typeIV({2, 5, 8, 11, 13, 16, 19, 21, 24, 27, 30});

  const HijriLeapPattern(this.leapYears);
  final Set<int> leapYears;
}

/// JDN of 1 Muharram 1 AH.
enum HijriEpoch {
  /// Thursday 15 July 622 (Julian). Used by the Misri calendar.
  astronomical(1948439),

  /// Friday 16 July 622 (Julian).
  civil(1948440);

  const HijriEpoch(this.jdn);
  final int jdn;
}

/// A tabular Hijri calendar configuration plus a user day adjustment.
class HijriCalendar {
  const HijriCalendar({
    this.pattern = HijriLeapPattern.misri,
    this.epoch = HijriEpoch.astronomical,
    this.adjustDays = 0,
  });

  /// The app default (Misri / Fatimid).
  static const misri = HijriCalendar();

  final HijriLeapPattern pattern;
  final HijriEpoch epoch;

  /// Days added when converting JDN -> Hijri (and subtracted the other way),
  /// for users whose local calendar runs a day ahead or behind.
  final int adjustDays;

  HijriCalendar withAdjust(int days) =>
      HijriCalendar(pattern: pattern, epoch: epoch, adjustDays: days);

  bool isLeap(int year) => pattern.leapYears.contains(_mod(year - 1, 30) + 1);

  int monthLength(int year, int month) {
    if (month.isOdd) return 30;
    if (month == 12 && isLeap(year)) return 30;
    return 29;
  }

  int _leapsBefore(int year) {
    final n = year - 1;
    final cycles = _floorDiv(n, 30);
    final rem = _mod(n, 30);
    var leaps = cycles * 11;
    for (final y in pattern.leapYears) {
      if (y <= rem) leaps++;
    }
    return leaps;
  }

  /// JDN of the given Hijri date. Year <= 0 means before the Hijra.
  int toJdn(int year, int month, int day) {
    assert(month >= 1 && month <= 12);
    final daysBeforeYear = (year - 1) * 354 + _leapsBefore(year);
    final daysBeforeMonth = 29 * (month - 1) + month ~/ 2;
    return epoch.jdn + daysBeforeYear + daysBeforeMonth + day - 1 - adjustDays;
  }

  HijriDate fromJdn(int jdn) {
    final j = jdn + adjustDays;
    // Estimate, then correct; the estimate is never off by more than one.
    var year = _floorDiv((j - epoch.jdn) * 30, 10631) + 1;
    // Unadjusted calendar: [j] already carries the adjustment.
    final cal = HijriCalendar(pattern: pattern, epoch: epoch);
    while (cal.toJdn(year, 1, 1) > j) {
      year--;
    }
    while (cal.toJdn(year + 1, 1, 1) <= j) {
      year++;
    }
    var month = 1;
    while (month < 12 && cal.toJdn(year, month + 1, 1) <= j) {
      month++;
    }
    final day = j - cal.toJdn(year, month, 1) + 1;
    return HijriDate(year, month, day);
  }
}

class HijriDate {
  const HijriDate(this.year, this.month, this.day);

  final int year;
  final int month;
  final int day;

  bool get beforeHijra => year <= 0;

  @override
  bool operator ==(Object other) =>
      other is HijriDate &&
      other.year == year &&
      other.month == month &&
      other.day == day;

  @override
  int get hashCode => Object.hash(year, month, day);

  @override
  String toString() => 'HijriDate($year-$month-$day)';
}

/// A Western (Julian/Gregorian) calendar date in astronomical year numbering.
class WesternDate {
  const WesternDate(this.year, this.month, this.day);

  final int year;
  final int month;
  final int day;

  /// True when [year] is BCE (astronomical year <= 0).
  bool get isBce => year <= 0;

  /// The year as people write it: 1 BCE for astronomical 0.
  int get displayYear => isBce ? 1 - year : year;

  @override
  bool operator ==(Object other) =>
      other is WesternDate &&
      other.year == year &&
      other.month == month &&
      other.day == day;

  @override
  int get hashCode => Object.hash(year, month, day);

  @override
  String toString() => 'WesternDate($year-$month-$day)';
}

/// First Gregorian day (15 October 1582).
const int kGregorianCutoverJdn = 2299161;

int gregorianToJdn(int y, int m, int d) {
  final a = _floorDiv(14 - m, 12);
  final yy = y + 4800 - a;
  final mm = m + 12 * a - 3;
  return d +
      _floorDiv(153 * mm + 2, 5) +
      365 * yy +
      _floorDiv(yy, 4) -
      _floorDiv(yy, 100) +
      _floorDiv(yy, 400) -
      32045;
}

int julianToJdn(int y, int m, int d) {
  final a = _floorDiv(14 - m, 12);
  final yy = y + 4800 - a;
  final mm = m + 12 * a - 3;
  return d + _floorDiv(153 * mm + 2, 5) + 365 * yy + _floorDiv(yy, 4) - 32083;
}

WesternDate jdnToGregorian(int jdn) {
  final a = jdn + 32044;
  final b = _floorDiv(4 * a + 3, 146097);
  final c = a - _floorDiv(146097 * b, 4);
  return _finish(b, c);
}

WesternDate jdnToJulian(int jdn) => _finish(0, jdn + 32082);

WesternDate _finish(int b, int c) {
  final d = _floorDiv(4 * c + 3, 1461);
  final e = c - _floorDiv(1461 * d, 4);
  final m = _floorDiv(5 * e + 2, 153);
  final day = e - _floorDiv(153 * m + 2, 5) + 1;
  final month = m + 3 - 12 * _floorDiv(m, 10);
  final year = 100 * b + d - 4800 + _floorDiv(m, 10);
  return WesternDate(year, month, day);
}

/// Western date -> JDN, Julian before the 1582 cutover, Gregorian after.
/// Dates in the skipped gap (5–14 Oct 1582) are read as Julian.
int westernToJdn(int y, int m, int d) {
  final g = gregorianToJdn(y, m, d);
  return g >= kGregorianCutoverJdn ? g : julianToJdn(y, m, d);
}

WesternDate jdnToWestern(int jdn) =>
    jdn >= kGregorianCutoverJdn ? jdnToGregorian(jdn) : jdnToJulian(jdn);

/// JDN of a [DateTime]'s calendar day (its own y/m/d, timezone ignored).
int jdnOfDateTime(DateTime t) => gregorianToJdn(t.year, t.month, t.day);

int _floorDiv(int a, int b) {
  final q = a ~/ b;
  return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q;
}

int _mod(int a, int b) => a - b * _floorDiv(a, b);
