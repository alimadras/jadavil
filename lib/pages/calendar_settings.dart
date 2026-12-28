import 'package:flutter/material.dart';

import 'package:jadavil/calendar/hijri.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/date_badge.dart';
import 'package:jadavil/widgets/linen_background.dart';

/// Hijri day adjustment (±2) with a live preview of today's date.
class CalendarSettingsPage extends StatelessWidget {
  const CalendarSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final jdn = jdnOfDateTime(DateTime.now());
    return Scaffold(
      appBar: AppBar(title: const Text('Calendar')),
      body: LinenBackground(
        child: ValueListenableBuilder<HijriCalendar>(
          valueListenable: CalendarService.instance.calendar,
          builder: (context, cal, _) => ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Center(child: DateBadge(jdn: jdn, large: true)),
              const SizedBox(height: 24),
              const Text(
                'Hijri dates use the Misri (Fatimid) tabular calendar. If '
                'your local calendar runs a day ahead or behind, adjust it '
                'here. Every date in the app follows this setting.',
                style: TextStyle(height: 1.5, color: AppColors.onSurface),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton.outlined(
                    icon: const Icon(Icons.remove),
                    tooltip: 'One day earlier',
                    onPressed: cal.adjustDays > -CalendarService.maxAdjust
                        ? () => CalendarService.instance
                            .setAdjust(cal.adjustDays - 1)
                        : null,
                  ),
                  SizedBox(
                    width: 120,
                    child: Text(
                      cal.adjustDays == 0
                          ? 'No adjustment'
                          : '${cal.adjustDays > 0 ? '+' : ''}${cal.adjustDays} '
                              'day${cal.adjustDays.abs() == 1 ? '' : 's'}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  IconButton.outlined(
                    icon: const Icon(Icons.add),
                    tooltip: 'One day later',
                    onPressed: cal.adjustDays < CalendarService.maxAdjust
                        ? () => CalendarService.instance
                            .setAdjust(cal.adjustDays + 1)
                        : null,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
