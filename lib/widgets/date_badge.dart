import 'package:flutter/material.dart';

import 'package:jadavil/calendar/date_format.dart';
import 'package:jadavil/calendar/hijri.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/theme.dart';

/// Shows one JDN in both calendars: Hijri (with Arabic month name) and
/// Western. Both lines always render. Listens to the user's Hijri
/// adjustment so a settings change updates every badge.
class DateBadge extends StatelessWidget {
  const DateBadge({
    super.key,
    required this.jdn,
    this.precision = DatePrecision.day,
    this.large = false,
  });

  final int jdn;
  final DatePrecision precision;
  final bool large;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<HijriCalendar>(
      valueListenable: CalendarService.instance.calendar,
      builder: (context, cal, _) {
        final h = cal.fromJdn(jdn);
        final w = jdnToWestern(jdn);
        final showArabic =
            precision == DatePrecision.day || precision == DatePrecision.month;
        return Container(
          padding: EdgeInsets.symmetric(
              horizontal: large ? 16 : 10, vertical: large ? 12 : 6),
          decoration: BoxDecoration(
            color: AppColors.primary.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.divider),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (showArabic)
                Text(
                  '${precision == DatePrecision.day ? '${h.day} ' : ''}'
                  '${kHijriMonthsAr[h.month - 1]}',
                  textDirection: TextDirection.rtl,
                  style: TextStyle(
                    fontFamily: kScriptFont,
                    fontSize: large ? 26 : 16,
                    color: AppColors.primary,
                    height: 1.3,
                  ),
                ),
              Text(
                formatHijri(h, precision: precision),
                style: TextStyle(
                  fontSize: large ? 15 : 12,
                  fontWeight: FontWeight.w600,
                  color: AppColors.onSurface,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                formatWestern(w, precision: precision),
                style: TextStyle(
                  fontSize: large ? 14 : 12,
                  color: AppColors.onSurfaceMuted,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
