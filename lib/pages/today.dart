import 'package:flutter/material.dart';

import 'package:jadavil/calendar/hijri.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/date_badge.dart';

/// "This day in history". Phase 1 renders today's dual date and the
/// Western/Hijri basis toggle; event cards plug into [_EventsPlaceholder]
/// once the local schema and sync land (Phase 2).
class Today extends StatelessWidget {
  const Today({super.key});

  @override
  Widget build(BuildContext context) {
    final jdn = jdnOfDateTime(DateTime.now());
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        Center(child: DateBadge(jdn: jdn, large: true)),
        const SizedBox(height: 16),
        ValueListenableBuilder<TodayBasis>(
          valueListenable: CalendarService.instance.todayBasis,
          builder: (context, basis, _) => Center(
            child: SegmentedButton<TodayBasis>(
              segments: const [
                ButtonSegment(
                    value: TodayBasis.western, label: Text('Gregorian day')),
                ButtonSegment(value: TodayBasis.hijri, label: Text('Hijri day')),
              ],
              selected: {basis},
              onSelectionChanged: (s) =>
                  CalendarService.instance.setTodayBasis(s.first),
            ),
          ),
        ),
        const SizedBox(height: 24),
        const _EventsPlaceholder(),
      ],
    );
  }
}

class _EventsPlaceholder extends StatelessWidget {
  const _EventsPlaceholder();

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            const Icon(Icons.auto_stories_outlined,
                size: 36, color: AppColors.accent),
            const SizedBox(height: 12),
            const Text(
              'No events on this day yet',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 16,
                color: AppColors.onSurface,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Cards for this date appear here once the history tables are '
              'seeded.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.onSurfaceMuted.withValues(alpha: 0.9)),
            ),
          ],
        ),
      ),
    );
  }
}
