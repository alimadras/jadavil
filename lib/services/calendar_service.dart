import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/calendar/hijri.dart';

/// Which calendar drives "today" on the Today page.
enum TodayBasis { western, hijri }

/// User calendar preferences: the Hijri day adjustment (±2) and whether
/// "this day" is matched on the Western or the Hijri date. Persisted in
/// SharedPreferences; widgets listen to [calendar] / [todayBasis].
class CalendarService {
  CalendarService._();
  static final CalendarService instance = CalendarService._();

  static const _kAdjustKey = 'hijri_adjust_days_v1';
  static const _kBasisKey = 'today_basis_v1';
  static const maxAdjust = 2;

  final ValueNotifier<HijriCalendar> calendar =
      ValueNotifier(HijriCalendar.misri);
  final ValueNotifier<TodayBasis> todayBasis =
      ValueNotifier(TodayBasis.western);

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final adj = (prefs.getInt(_kAdjustKey) ?? 0).clamp(-maxAdjust, maxAdjust);
    calendar.value = HijriCalendar.misri.withAdjust(adj);
    todayBasis.value = prefs.getString(_kBasisKey) == 'hijri'
        ? TodayBasis.hijri
        : TodayBasis.western;
  }

  Future<void> setAdjust(int days) async {
    final adj = days.clamp(-maxAdjust, maxAdjust);
    calendar.value = HijriCalendar.misri.withAdjust(adj);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kAdjustKey, adj);
  }

  Future<void> setTodayBasis(TodayBasis basis) async {
    todayBasis.value = basis;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kBasisKey, basis.name);
  }
}
