import 'package:flutter/material.dart';

import 'package:jadavil/data/imam_reigns.dart';
import 'package:jadavil/models/event.dart';
import 'package:jadavil/pages/event_detail.dart';
import 'package:jadavil/services/meanwhile_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/timeline/timeline_item.dart';

/// "Meanwhile in the world" beside a Fatimi event: what else was happening
/// then, in small tiles through time. Nothing for other events, or when
/// nothing is known. Tapping a tile opens that event.
class MeanwhileStrip extends StatefulWidget {
  const MeanwhileStrip({super.key, required this.event});

  final HistEvent event;

  @override
  State<MeanwhileStrip> createState() => _MeanwhileStripState();
}

class _MeanwhileStripState extends State<MeanwhileStrip> {
  /// Null while loading.
  List<TimelineItem>? _items;
  int? _jdn;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(MeanwhileStrip old) {
    super.didUpdateWidget(old);
    // Another card, or its date was corrected.
    _load();
  }

  Future<void> _load() async {
    final jdn = MeanwhileService.appliesTo(widget.event) ? widget.event.date.jdn : null;
    if (jdn == _jdn) return;
    _jdn = jdn;
    _items = jdn == null ? const [] : MeanwhileService.instance.cached(jdn);
    if (jdn == null || _items != null) return;
    var items = const <TimelineItem>[];
    try {
      items = await MeanwhileService.instance.around(jdn);
    } catch (_) {
      // Nothing to show is fine: the strip is an extra.
    }
    if (mounted && _jdn == jdn) setState(() => _items = items);
  }

  Future<void> _open(TimelineItem it) async {
    HistEvent? e;
    try {
      e = await SyncService.instance.loadEvent(it.id);
    } catch (_) {
      e = null;
    }
    if (!mounted) return;
    final found = e;
    if (found == null) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('That event could not be opened. Try again when you are online.')));
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => EventDetailPage(event: found)));
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    if (items != null && items.isEmpty) return const SizedBox.shrink();
    final time = imamTimeLabel(widget.event.date.displayYear);
    return Column(
      key: const ValueKey('meanwhile'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(4, 6, 4, 2),
          child: Text('MEANWHILE IN THE WORLD',
              style: TextStyle(fontSize: 11, letterSpacing: 1.1, fontWeight: FontWeight.w700, color: AppColors.accent)),
        ),
        if (time != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
            child: Text(time, style: const TextStyle(fontSize: 11.5, color: AppColors.onSurfaceMuted)),
          ),
        SizedBox(
          height: 96,
          child: items == null
              ? const SizedBox.shrink() // keeps its place while loading
              : ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: items.length,
                  separatorBuilder: (context, i) => const SizedBox(width: 8),
                  itemBuilder: (context, i) => _Tile(
                    item: items[i],
                    eventYear: widget.event.date.displayYear,
                    onTap: () => _open(items[i]),
                  ),
                ),
        ),
      ],
    );
  }
}

/// "same year", "3 years earlier", "1 year later"; null without both years.
String? yearsApart(int? eventYear, int? otherYear) {
  if (eventYear == null || otherYear == null) return null;
  final d = otherYear - eventYear;
  if (d == 0) return 'same year';
  final n = d.abs();
  return '$n ${n == 1 ? 'year' : 'years'} ${d < 0 ? 'earlier' : 'later'}';
}

class _Tile extends StatelessWidget {
  const _Tile({required this.item, required this.eventYear, required this.onTap});
  final TimelineItem item;
  final int? eventYear;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final apart = yearsApart(eventYear, item.year);
    return Material(
      color: AppColors.primary.withValues(alpha: 0.06),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        key: ValueKey('meanwhile_${item.id}'),
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          width: 184,
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.divider),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text([if (item.year != null) '${item.year}', if (apart != null) apart].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.primary)),
            const SizedBox(height: 4),
            Text(item.title,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, height: 1.3, color: AppColors.onSurface)),
          ]),
        ),
      ),
    );
  }
}
