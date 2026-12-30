import 'package:flutter/material.dart';

import 'package:jadavil/models/event.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/year_scrubber.dart' show scrubberLabel;

/// "Recent and relevant to you" under the Latest deck: events from the
/// years the reader can have lived through, ranked for them (where they are,
/// what they marked interesting), each with its own **I was there** button.
/// Tapping a tile opens the event.
class RecentForYouStrip extends StatelessWidget {
  const RecentForYouStrip({
    super.key,
    required this.events,
    required this.witnessed,
    required this.onOpen,
    required this.onWitness,
  });

  final List<HistEvent> events;
  final Set<int> witnessed;
  final ValueChanged<HistEvent> onOpen;
  final ValueChanged<HistEvent> onWitness;

  @override
  Widget build(BuildContext context) {
    if (events.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      const Padding(
        padding: EdgeInsets.fromLTRB(16, 6, 16, 2),
        child: Row(children: [
          Icon(Icons.front_hand_outlined, size: 15, color: AppColors.accent),
          SizedBox(width: 5),
          Expanded(
            child: Text('RECENT AND RELEVANT TO YOU',
                style: TextStyle(fontSize: 11, letterSpacing: 1.1, fontWeight: FontWeight.w700, color: AppColors.accent)),
          ),
        ]),
      ),
      const Padding(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 4),
        child: Text('Were you there? Your testimony becomes part of the record.',
            style: TextStyle(fontSize: 11.5, color: AppColors.onSurfaceMuted)),
      ),
      SizedBox(
        height: 136,
        child: ListView.separated(
          key: const ValueKey('recent_strip'),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          scrollDirection: Axis.horizontal,
          itemCount: events.length,
          separatorBuilder: (context, i) => const SizedBox(width: 8),
          itemBuilder: (context, i) {
            final e = events[i];
            return _RecentTile(
              event: e,
              witnessed: witnessed.contains(e.id),
              onOpen: () => onOpen(e),
              onWitness: () => onWitness(e),
            );
          },
        ),
      ),
    ]);
  }
}

class _RecentTile extends StatelessWidget {
  const _RecentTile({required this.event, required this.witnessed, required this.onOpen, required this.onWitness});
  final HistEvent event;
  final bool witnessed;
  final VoidCallback onOpen;
  final VoidCallback onWitness;

  @override
  Widget build(BuildContext context) {
    final where = event.place?.country ?? event.place?.name;
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        key: ValueKey('recent_${event.id}'),
        borderRadius: BorderRadius.circular(10),
        onTap: onOpen,
        child: Container(
          width: 184,
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.divider),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text([scrubberLabel(event), if (where != null) where].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.primary)),
            const SizedBox(height: 3),
            Expanded(
              child: Text(event.title,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, height: 1.3, color: AppColors.onSurface)),
            ),
            SizedBox(
              height: 32,
              child: witnessed
                  ? TextButton.icon(
                      key: ValueKey('recent_witness_${event.id}'),
                      style: TextButton.styleFrom(
                          padding: EdgeInsets.zero, visualDensity: VisualDensity.compact, foregroundColor: AppColors.accent),
                      onPressed: onWitness,
                      icon: const Icon(Icons.check_circle, size: 16),
                      label: const Text('You were there', style: TextStyle(fontSize: 12)),
                    )
                  : OutlinedButton.icon(
                      key: ValueKey('recent_witness_${event.id}'),
                      style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8), visualDensity: VisualDensity.compact),
                      onPressed: onWitness,
                      icon: const Icon(Icons.front_hand_outlined, size: 16),
                      label: const Text('I was there', style: TextStyle(fontSize: 12)),
                    ),
            ),
          ]),
        ),
      ),
    );
  }
}
