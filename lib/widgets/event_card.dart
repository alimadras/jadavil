import 'package:flutter/material.dart';

import 'package:jadavil/models/event.dart';
import 'package:jadavil/services/reading_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/engage_sheets.dart' show textDirectionFor;

/// One "this day in history" card: year in both calendars, category,
/// status, title, place, main characters and sources. Tapping opens the
/// detail page (wired by the caller through [onTap]).
class EventCard extends StatelessWidget {
  const EventCard({super.key, required this.event, this.onTap, this.compact = false, this.footer});

  final HistEvent event;
  final VoidCallback? onTap;

  /// Smaller type and spacing (the home deck, where the actions sit under it).
  final bool compact;

  /// Shown at the bottom, inside the card (the home deck's actions).
  final Widget? footer;

  static const int maxPeopleChips = 3;

  @override
  Widget build(BuildContext context) {
    final e = event;
    return ValueListenableBuilder<String?>(
      valueListenable: ReadingService.instance.lang,
      builder: (context, lang, _) => _build(context, e, e.translationIn(lang)),
    );
  }

  Widget _build(BuildContext context, HistEvent e, EventTranslation? tr) {
    final extra = tr != null ? tr.summary : e.extraSummary;
    final people = e.people.take(maxPeopleChips).toList();
    final morePeople = e.people.length - people.length;
    final attribution = e.attributionSource;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: compact ? const EdgeInsets.fromLTRB(12, 10, 12, 10) : const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  YearTag(date: e.date),
                  const SizedBox(width: 10),
                  Expanded(child: _CategoryLine(event: e)),
                  // Nearly every event waits for readers' votes: only the
                  // outcome (verified / disputed) is worth a chip on a card.
                  if (e.status != EventStatus.pending) StatusChip(status: e.status),
                ],
              ),
              SizedBox(height: compact ? 8 : 10),
              Text(
                tr?.title ?? e.title,
                textDirection: tr == null ? null : textDirectionFor(ReadingService.instance.lang.value),
                style: TextStyle(
                  fontSize: compact ? 14.5 : 16,
                  height: 1.3,
                  fontWeight: FontWeight.w400,
                  color: AppColors.onSurface,
                ),
              ),
              if (extra != null) ...[
                const SizedBox(height: 4),
                Text(
                  extra,
                  maxLines: compact ? 5 : 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: compact ? 12.5 : 14, height: 1.35, color: AppColors.onSurfaceMuted),
                ),
              ],
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  if (e.place != null)
                    Pill(icon: Icons.place_outlined, label: e.place!.label)
                  else if (e.needsLocation)
                    const Pill(
                      icon: Icons.wrong_location_outlined,
                      label: 'Location needed',
                      bg: AppColors.warningBg,
                      fg: AppColors.warningFg,
                    ),
                  for (final p in people)
                    Pill(icon: Icons.person_outline, label: p.name),
                  if (morePeople > 0) Pill(label: '+$morePeople'),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  const Icon(Icons.menu_book_outlined,
                      size: 15, color: AppColors.onSurfaceMuted),
                  const SizedBox(width: 4),
                  Text(
                    e.sources.length == 1 ? '1 source' : '${e.sources.length} sources',
                    style: const TextStyle(fontSize: 12, color: AppColors.onSurfaceMuted),
                  ),
                  const Spacer(),
                  if (attribution != null)
                    Flexible(
                      child: Text(
                        'Wikipedia · ${attribution.license}',
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 11, color: AppColors.onSurfaceMuted),
                      ),
                    ),
                ],
              ),
              if (footer != null) ...[
                const Divider(height: 18),
                footer!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _CategoryLine extends StatelessWidget {
  const _CategoryLine({required this.event});
  final HistEvent event;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 6,
        children: [
          Icon(categoryIcon(event.category), size: 16, color: AppColors.primary),
          Text(
            event.category.label,
            style: const TextStyle(
                fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.primary),
          ),
          if (event.selected)
            const Tooltip(
              message: 'Featured on this day',
              child: Icon(Icons.star_rounded, size: 16, color: AppColors.accent),
            ),
        ],
      ),
    );
  }
}

IconData categoryIcon(EventCategory c) => switch (c) {
      EventCategory.event => Icons.flag_outlined,
      EventCategory.birth => Icons.child_care_outlined,
      EventCategory.death => Icons.local_florist_outlined,
      EventCategory.observance => Icons.celebration_outlined,
    };

/// The event's year in both calendars ("1776" over "1190 AH"), or
/// "Every year" for a recurring observance.
class YearTag extends StatelessWidget {
  const YearTag({super.key, required this.date});
  final EventDate date;

  @override
  Widget build(BuildContext context) {
    final western = date.yearLabel;
    final h = date.hijri;
    final hijri = h == null ? null : (h.y <= 0 ? '${1 - h.y} BH' : '${h.y} AH');
    return Container(
      constraints: const BoxConstraints(minWidth: 64),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: AppColors.primary,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            western ?? 'Every year',
            style: TextStyle(
              color: AppColors.accent,
              fontWeight: FontWeight.w700,
              fontSize: western == null ? 12 : 16,
            ),
          ),
          if (hijri != null && !date.recurring)
            Text(
              hijri,
              style: TextStyle(
                  color: AppColors.surface.withValues(alpha: 0.85), fontSize: 11),
            ),
        ],
      ),
    );
  }
}

class StatusChip extends StatelessWidget {
  const StatusChip({super.key, required this.status});
  final EventStatus status;

  @override
  Widget build(BuildContext context) {
    final (bg, fg, icon) = switch (status) {
      EventStatus.verified => (AppColors.verifiedBg, AppColors.verifiedFg, Icons.verified_outlined),
      EventStatus.disputed => (AppColors.disputedBg, AppColors.disputedFg, Icons.report_outlined),
      EventStatus.pending => (AppColors.pendingBg, AppColors.pendingFg, Icons.hourglass_empty),
    };
    return Pill(icon: icon, label: status.label, bg: bg, fg: fg);
  }
}

/// Small rounded label used on cards.
class Pill extends StatelessWidget {
  const Pill({
    super.key,
    required this.label,
    this.icon,
    this.bg = AppColors.scaffold,
    this.fg = AppColors.onSurface,
  });

  final String label;
  final IconData? icon;
  final Color bg;
  final Color fg;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.divider.withValues(alpha: 0.7)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: fg),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: fg),
            ),
          ),
        ],
      ),
    );
  }
}
