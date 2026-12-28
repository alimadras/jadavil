import 'package:jadavil/calendar/hijri.dart';

const List<String> kWesternMonths = [
  'January', 'February', 'March', 'April', 'May', 'June', //
  'July', 'August', 'September', 'October', 'November', 'December',
];

/// Transliterated Hijri month names with their honorifics. Spelling lives
/// here only; change it in one place.
const List<String> kHijriMonths = [
  'Moharram al-Haraam', 'Safar al-Muzaffar', 'Rabi al-Awwal', //
  'Rabi al-Aakhar', 'Jumada al-Ula', 'Jumada al-Ukhra', //
  'Rajab al-Asab', 'Shabaan al-Karim', 'Ramadaan al-Moazzam', //
  'Shawwal al-Mukarram', 'Zilqadah al-Haraam', 'Zilhaj al-Haraam',
];

const List<String> kHijriMonthsAr = [
  'محرم الحرام', 'صفر المظفر', 'ربيع الأول', 'ربيع الآخر', //
  'جمادى الأولى', 'جمادى الأخرى', 'رجب الأصب', 'شعبان الكريم', //
  'رمضان المعظم', 'شوال المكرم', 'ذو القعدة الحرام', 'ذو الحجة الحرام',
];

/// How precisely an event's date is known. Drives what the badge shows so an
/// approximate date is never presented as exact.
enum DatePrecision { day, month, year, approximate }

String formatWestern(WesternDate d,
    {DatePrecision precision = DatePrecision.day}) {
  final era = d.isBce ? ' BCE' : '';
  final y = '${d.displayYear}$era';
  return switch (precision) {
    DatePrecision.day => '${d.day} ${kWesternMonths[d.month - 1]} $y',
    DatePrecision.month => '${kWesternMonths[d.month - 1]} $y',
    DatePrecision.year => y,
    DatePrecision.approximate => 'c. $y',
  };
}

String formatHijri(HijriDate d,
    {DatePrecision precision = DatePrecision.day}) {
  final y = d.beforeHijra ? '${1 - d.year} BH' : '${d.year} AH';
  return switch (precision) {
    DatePrecision.day => '${d.day} ${kHijriMonths[d.month - 1]} $y',
    DatePrecision.month => '${kHijriMonths[d.month - 1]} $y',
    DatePrecision.year => y,
    DatePrecision.approximate => 'c. $y',
  };
}
