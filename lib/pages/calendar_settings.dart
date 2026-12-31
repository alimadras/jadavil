import 'package:flutter/material.dart';

import 'package:jadavil/calendar/hijri.dart';
import 'package:jadavil/data/countries.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/services/home_place_service.dart';
import 'package:jadavil/services/reading_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/date_badge.dart';
import 'package:jadavil/widgets/engage_sheets.dart' show kTranslationLanguages;
import 'package:jadavil/widgets/linen_background.dart';

/// Hijri day adjustment (±2) with a live preview of today's date, and the
/// reading language for reader translations.
class CalendarSettingsPage extends StatelessWidget {
  const CalendarSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final jdn = jdnOfDateTime(DateTime.now());
    return Scaffold(
      appBar: AppBar(title: const Text('Calendar & language')),
      body: LinenBackground(
        child: ValueListenableBuilder<HijriCalendar>(
          valueListenable: CalendarService.instance.calendar,
          builder: (context, cal, _) => ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Center(child: DateBadge(jdn: jdn, large: true)),
              const SizedBox(height: 24),
              const Text(
                'Hijri dates use the Misri (Fatimi) tabular calendar. If '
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
              const SizedBox(height: 32),
              const Text('Reading language',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
              const SizedBox(height: 6),
              const Text(
                'When an event has a translation into this language (one readers '
                'agreed with, or a machine translation), you see it instead of '
                'the original. The Fatimi history can be read in English.',
                style: TextStyle(height: 1.5, color: AppColors.onSurfaceMuted),
              ),
              const SizedBox(height: 8),
              ValueListenableBuilder<String?>(
                valueListenable: ReadingService.instance.lang,
                builder: (context, lang, _) => DropdownButtonFormField<String?>(
                  key: const ValueKey('reading_lang'),
                  initialValue: lang,
                  decoration: const InputDecoration(labelText: 'Show events in'),
                  items: [
                    const DropdownMenuItem<String?>(value: null, child: Text('The original')),
                    for (final e in kTranslationLanguages.entries)
                      DropdownMenuItem<String?>(value: e.key, child: Text(e.value)),
                  ],
                  onChanged: ReadingService.instance.setLang,
                ),
              ),
              const SizedBox(height: 32),
              const Text('Where you are',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
              const SizedBox(height: 6),
              const Text(
                'Events from your country, then your region, rank higher in '
                '"Most relevant today". It stays on this phone.',
                style: TextStyle(height: 1.5, color: AppColors.onSurfaceMuted),
              ),
              const SizedBox(height: 8),
              ValueListenableBuilder<String?>(
                valueListenable: HomePlaceService.instance.choice,
                builder: (context, choice, _) {
                  final device = HomePlaceService.instance.deviceIso;
                  final deviceName = device == null ? null : kCountriesByIso[device]?.$1;
                  final names = kCountriesByIso.entries.toList()
                    ..sort((a, b) => a.value.$1.compareTo(b.value.$1));
                  return DropdownButtonFormField<String?>(
                    key: const ValueKey('home_country'),
                    initialValue: choice,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Country'),
                    items: [
                      DropdownMenuItem<String?>(
                        value: null,
                        child: Text(deviceName == null ? "The phone's region" : "The phone's region ($deviceName)",
                            overflow: TextOverflow.ellipsis),
                      ),
                      const DropdownMenuItem<String?>(value: 'none', child: Text("Don't use")),
                      for (final e in names)
                        DropdownMenuItem<String?>(value: e.key, child: Text(e.value.$1, overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: HomePlaceService.instance.set,
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
