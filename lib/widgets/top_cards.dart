import 'package:flutter/material.dart';

import 'package:jadavil/models/event.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/timeline/timeline_lod.dart' show relevanceTier;
import 'package:jadavil/widgets/year_scrubber.dart' show scrubberLabel;

/// The day's most relevant events: selected first, then relevance; ties by id.
List<HistEvent> topRelevant(List<HistEvent> events, {int? except, int count = 5}) {
  final l = [for (final e in events) if (e.id != except) e]
    ..sort((a, b) {
      if (a.selected != b.selected) return a.selected ? -1 : 1;
      final r = b.relevance.compareTo(a.relevance);
      return r != 0 ? r : a.id.compareTo(b.id);
    });
  return l.take(count).toList();
}

/// "Top relevant today" under the home card: small tinted tiles in a
/// horizontal row, deliberately unlike the white engagement card (no
/// actions, no shadow). Tapping one brings it up as the main card.
class TopRelevantStrip extends StatelessWidget {
  const TopRelevantStrip({super.key, required this.events, required this.marked, required this.onTap});

  final List<HistEvent> events;
  final Set<int> marked;
  final ValueChanged<HistEvent> onTap;

  @override
  Widget build(BuildContext context) {
    if (events.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Padding(
        padding: EdgeInsets.fromLTRB(4, 6, 4, 6),
        child: Text('MOST RELEVANT TODAY',
            style: TextStyle(fontSize: 11, letterSpacing: 1.1, fontWeight: FontWeight.w700, color: AppColors.accent)),
      ),
      SizedBox(
        height: 96,
        child: ListView.separated(
          key: const ValueKey('top_relevant'),
          scrollDirection: Axis.horizontal,
          itemCount: events.length,
          separatorBuilder: (context, i) => const SizedBox(width: 8),
          itemBuilder: (context, i) => _TopTile(
            event: events[i],
            marked: marked.contains(events[i].id),
            onTap: () => onTap(events[i]),
          ),
        ),
      ),
    ]);
  }
}

class _TopTile extends StatelessWidget {
  const _TopTile({required this.event, required this.marked, required this.onTap});
  final HistEvent event;
  final bool marked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tierColor = switch (relevanceTier(event.relevance)) {
      1 => AppColors.timelineTier1,
      2 => AppColors.timelineTier2,
      _ => AppColors.timelineTier3,
    };
    return Material(
      color: AppColors.primary.withValues(alpha: 0.06),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        key: ValueKey('top_${event.id}'),
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          width: 168,
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.divider),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Container(width: 8, height: 8, decoration: BoxDecoration(color: tierColor, shape: BoxShape.circle)),
              const SizedBox(width: 6),
              Expanded(
                child: Text(scrubberLabel(event),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.primary)),
              ),
              if (marked) const Icon(Icons.check_circle, size: 14, color: AppColors.accent),
            ]),
            const SizedBox(height: 4),
            Text(event.title,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, height: 1.3, color: AppColors.onSurface)),
          ]),
        ),
      ),
    );
  }
}

/// "New in Jadavil" under the most relevant tiles: the newest entries, in
/// smaller gold-tinted tiles (kind and year only, two lines of title) so
/// they never read as the day's relevant ones. *See all* opens the Latest page.
class LatestStrip extends StatelessWidget {
  const LatestStrip({super.key, required this.events, required this.marked, required this.onTap, this.onSeeAll});

  final List<HistEvent> events;
  final Set<int> marked;
  final ValueChanged<HistEvent> onTap;
  final VoidCallback? onSeeAll;

  @override
  Widget build(BuildContext context) {
    if (events.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 10, 0, 2),
        child: Row(children: [
          const Icon(Icons.fiber_new, size: 16, color: AppColors.primary),
          const SizedBox(width: 4),
          const Expanded(
            child: Text('NEW IN JADAVIL',
                style: TextStyle(fontSize: 10.5, letterSpacing: 1.1, fontWeight: FontWeight.w700, color: AppColors.primary)),
          ),
          if (onSeeAll != null)
            TextButton(
              key: const ValueKey('latest_see_all'),
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact, textStyle: const TextStyle(fontSize: 12)),
              onPressed: onSeeAll,
              child: const Text('See all'),
            ),
        ]),
      ),
      SizedBox(
        height: 70,
        child: ListView.separated(
          key: const ValueKey('latest_strip'),
          scrollDirection: Axis.horizontal,
          itemCount: events.length,
          separatorBuilder: (context, i) => const SizedBox(width: 6),
          itemBuilder: (context, i) {
            final e = events[i];
            return Material(
              color: AppColors.accent.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(8),
              child: InkWell(
                key: ValueKey('new_${e.id}'),
                borderRadius: BorderRadius.circular(8),
                onTap: () => onTap(e),
                child: Container(
                  width: 136,
                  padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Expanded(
                        child: Text('${e.category.label} · ${scrubberLabel(e)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 10, color: AppColors.onSurfaceMuted)),
                      ),
                      if (marked.contains(e.id)) const Icon(Icons.check_circle, size: 12, color: AppColors.primary),
                    ]),
                    const SizedBox(height: 2),
                    Text(e.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11, height: 1.25, color: AppColors.onSurface)),
                  ]),
                ),
              ),
            );
          },
        ),
      ),
    ]);
  }
}
