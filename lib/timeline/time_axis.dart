// Axis ticks for the timeline, in the Western or the Hijri calendar. Pure
// Dart, unit-tested. The step adapts to the zoom: millennia down to days.

import 'package:jadavil/calendar/date_format.dart';
import 'package:jadavil/calendar/hijri.dart';

enum AxisCalendar { western, hijri }

class AxisTick {
  const AxisTick(this.jdn, this.label);
  final int jdn;
  final String label;
  @override
  String toString() => 'AxisTick($jdn, $label)';
}

const _yearSteps = [1, 2, 5, 10, 20, 50, 100, 200, 500, 1000, 2000, 5000];
const _monthSteps = [1, 3, 6];
const _daySteps = [1, 2, 7, 14];

const _shortWestern = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String _shortHijri(int m) => kHijriMonths[m - 1].split(' ').first;

/// Year label: "1453", "500 BCE"; Hijri "857 AH", "12 BH".
String axisYearLabel(int astronomicalYear, AxisCalendar cal) {
  if (cal == AxisCalendar.hijri) {
    return astronomicalYear <= 0 ? '${1 - astronomicalYear} BH' : '$astronomicalYear AH';
  }
  return astronomicalYear <= 0 ? '${1 - astronomicalYear} BCE' : '$astronomicalYear';
}

int _yearStart(int y, AxisCalendar cal) =>
    cal == AxisCalendar.hijri ? HijriCalendar.misri.toJdn(y, 1, 1) : westernToJdn(y, 1, 1);

int _monthStart(int y, int m, AxisCalendar cal) =>
    cal == AxisCalendar.hijri ? HijriCalendar.misri.toJdn(y, m, 1) : westernToJdn(y, m, 1);

({int y, int m, int d}) _ymd(int jdn, AxisCalendar cal) {
  if (cal == AxisCalendar.hijri) {
    final h = HijriCalendar.misri.fromJdn(jdn);
    return (y: h.year, m: h.month, d: h.day);
  }
  final w = jdnToWestern(jdn);
  return (y: w.year, m: w.month, d: w.day);
}

/// Historical numbering (no year 0): 1 BCE = -1. Ticks land on round
/// historical years, so the labels read "500 BCE", not "501 BCE".
int _hist(int astro) => astro > 0 ? astro : astro - 1;
int _astro(int hist) => hist > 0 ? hist : hist + 1;

int? _smallestFitting(List<int> steps, double unitPx, double minPx) {
  for (final st in steps) {
    if (st * unitPx >= minPx) return st;
  }
  return null;
}

/// Ticks at least [minPx] apart between [start] and [end] (JDNs): days when
/// a fortnight fits, else months when half a year fits, else years.
List<AxisTick> axisTicks(double start, double end, double widthPx, AxisCalendar cal,
    {double minPx = 80}) {
  final span = end - start;
  if (span <= 0 || widthPx <= 0) return const [];
  final pxPerDay = widthPx / span;
  final s = start.floor(), e = end.ceil();
  final out = <AxisTick>[];
  String month(int m) => cal == AxisCalendar.hijri ? _shortHijri(m) : _shortWestern[m - 1];

  final dayStep = _smallestFitting(_daySteps, pxPerDay, minPx);
  if (dayStep != null) {
    for (var j = (s / dayStep).ceil() * dayStep; j <= e; j += dayStep) {
      final d = _ymd(j, cal);
      out.add(AxisTick(j, '${d.d} ${month(d.m)}'));
    }
    return out;
  }

  final monthStep = _smallestFitting(_monthSteps, 29.5 * pxPerDay, minPx);
  if (monthStep != null) {
    final d0 = _ymd(s, cal);
    var y = d0.y, m = ((d0.m - 1) ~/ monthStep) * monthStep + 1;
    while (true) {
      final j = _monthStart(y, m, cal);
      if (j > e) break;
      if (j >= s) out.add(AxisTick(j, m == 1 ? '${month(m)} ${axisYearLabel(y, cal)}' : month(m)));
      m += monthStep;
      if (m > 12) {
        m -= 12;
        y++;
      }
    }
    return out;
  }

  final yearDays = cal == AxisCalendar.hijri ? 354.37 : 365.25;
  final yearStep = _smallestFitting(_yearSteps, yearDays * pxPerDay, minPx) ?? _yearSteps.last;
  final h0 = _hist(_ymd(s, cal).y), hEnd = _hist(_ymd(e, cal).y);
  for (var h = (h0 / yearStep).floor() * yearStep; h <= hEnd; h += yearStep) {
    if (h == 0) continue;
    final y = _astro(h);
    final j = _yearStart(y, cal);
    if (j >= s && j <= e) out.add(AxisTick(j, axisYearLabel(y, cal)));
  }
  return out;
}
