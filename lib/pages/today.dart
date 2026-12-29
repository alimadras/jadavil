import 'package:flutter/material.dart';

import 'package:jadavil/calendar/date_format.dart';
import 'package:jadavil/calendar/hijri.dart';
import 'package:jadavil/models/event.dart';
import 'package:jadavil/pages/event_detail.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/date_badge.dart';
import 'package:jadavil/widgets/event_card.dart';

/// "This day in history": the day's dual date, the Western/Hijri basis
/// toggle, day stepping, category filter and the event cards. Cards come
/// from the local cache at once and from the server when the cache is
/// missing or stale (see [SyncService.loadDay]); pull to force a refresh.
class Today extends StatefulWidget {
  const Today({super.key, this.section});

  /// Only this section's cards (the Fatimid history page). The day's cache
  /// holds every section the reader may see; this narrows it on the device.
  final String? section;

  @override
  State<Today> createState() => _TodayState();
}

class _TodayState extends State<Today> {
  /// Days away from the real today (the arrows step it).
  int _offset = 0;
  EventCategory? _filter;

  List<HistEvent> _events = const [];
  bool _loading = true;
  String? _error;
  int _generation = 0;

  final _calendar = CalendarService.instance.calendar;
  final _basis = CalendarService.instance.todayBasis;

  @override
  void initState() {
    super.initState();
    _calendar.addListener(_load);
    _basis.addListener(_load);
    DBHelper.instance.changes.addListener(_requery);
    _load();
  }

  @override
  void dispose() {
    _calendar.removeListener(_load);
    _basis.removeListener(_load);
    DBHelper.instance.changes.removeListener(_requery);
    super.dispose();
  }

  int get _jdn => jdnOfDateTime(DateTime.now()) + _offset;

  DayBasis get _dayBasis =>
      _basis.value == TodayBasis.hijri ? DayBasis.hijri : DayBasis.western;

  /// (month, day) of the shown day in the active basis. The Hijri day uses
  /// the user's adjustment: it is *their* today.
  (int, int) get _monthDay {
    if (_dayBasis == DayBasis.hijri) {
      final h = _calendar.value.fromJdn(_jdn);
      return (h.month, h.day);
    }
    final w = jdnToWestern(_jdn);
    return (w.month, w.day);
  }

  Future<void> _load({bool force = false}) async {
    final gen = ++_generation;
    _loading = true;
    _error = null;
    // The first call runs from initState, where setState is not allowed.
    if (gen > 1) setState(() {});
    final (m, d) = _monthDay;
    final res = await SyncService.instance.loadDay(_dayBasis, m, d, force: force);
    if (!mounted || gen != _generation) return;
    setState(() {
      _events = _inSection(res.events);
      _error = res.error;
      _loading = false;
    });
  }

  /// Cache changed underneath (sync): re-read without touching the network.
  Future<void> _requery() async {
    if (_loading) return;
    final gen = _generation;
    final (m, d) = _monthDay;
    final events = await DBHelper.instance.eventsOnDay(_dayBasis, m, d);
    if (!mounted || gen != _generation) return;
    setState(() => _events = _inSection(events));
  }

  List<HistEvent> _inSection(List<HistEvent> events) => widget.section == null
      ? events
      : events.where((e) => e.section == widget.section).toList();

  void _step(int delta) {
    _offset += delta;
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final shown = _filter == null
        ? _events
        : _events.where((e) => e.category == _filter).toList();
    final counts = <EventCategory, int>{};
    for (final e in _events) {
      counts[e.category] = (counts[e.category] ?? 0) + 1;
    }

    return RefreshIndicator(
      onRefresh: () => _load(force: true),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                tooltip: 'Previous day',
                icon: const Icon(Icons.chevron_left),
                onPressed: () => _step(-1),
              ),
              Flexible(child: DateBadge(jdn: _jdn, large: true)),
              IconButton(
                tooltip: 'Next day',
                icon: const Icon(Icons.chevron_right),
                onPressed: () => _step(1),
              ),
            ],
          ),
          if (_offset != 0)
            Center(
              child: TextButton.icon(
                onPressed: () {
                  _offset = 0;
                  _load();
                },
                icon: const Icon(Icons.today, size: 18),
                label: const Text('Back to today'),
              ),
            ),
          const SizedBox(height: 12),
          ValueListenableBuilder<TodayBasis>(
            valueListenable: _basis,
            builder: (context, basis, _) => Center(
              child: SegmentedButton<TodayBasis>(
                segments: const [
                  ButtonSegment(value: TodayBasis.western, label: Text('Gregorian day')),
                  ButtonSegment(value: TodayBasis.hijri, label: Text('Hijri day')),
                ],
                selected: {basis},
                onSelectionChanged: (s) => CalendarService.instance.setTodayBasis(s.first),
              ),
            ),
          ),
          const SizedBox(height: 4),
          Center(child: _DayCaption(basis: _dayBasis, monthDay: _monthDay)),
          const SizedBox(height: 12),
          if (_events.isNotEmpty)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: [
                _filterChip(null, 'All', _events.length),
                for (final c in EventCategory.values)
                  if ((counts[c] ?? 0) > 0) _filterChip(c, '${c.label}s', counts[c]!),
              ]),
            ),
          if (_error != null && _events.isNotEmpty) const _OfflineBanner(),
          const SizedBox(height: 8),
          if (_loading && _events.isEmpty)
            const Padding(
              padding: EdgeInsets.all(40),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_events.isEmpty)
            _EmptyCard(error: _error, onRetry: () => _load(force: true))
          else
            for (final e in shown)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: EventCard(
                  event: e,
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => EventDetailPage(event: e),
                  )),
                ),
              ),
        ],
      ),
    );
  }

  Widget _filterChip(EventCategory? c, String label, int n) => Padding(
        padding: const EdgeInsets.only(right: 6),
        child: ChoiceChip(
          label: Text('$label · $n'),
          selected: _filter == c,
          onSelected: (_) => setState(() => _filter = c),
        ),
      );
}

/// "Events on 26 December" / "Events on 16 Zilqad al-Haraam".
class _DayCaption extends StatelessWidget {
  const _DayCaption({required this.basis, required this.monthDay});
  final DayBasis basis;
  final (int, int) monthDay;

  @override
  Widget build(BuildContext context) {
    final (m, d) = monthDay;
    final name = basis == DayBasis.hijri ? kHijriMonths[m - 1] : kWesternMonths[m - 1];
    return Text(
      'Events on $d $name, in every year',
      style: const TextStyle(fontSize: 13, color: AppColors.onSurfaceMuted),
    );
  }
}

class _OfflineBanner extends StatelessWidget {
  const _OfflineBanner();

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: AppColors.warningBg,
          borderRadius: BorderRadius.circular(8),
        ),
        child: const Row(children: [
          Icon(Icons.cloud_off, size: 18, color: AppColors.warningFg),
          SizedBox(width: 8),
          Expanded(
            child: Text('Offline: showing saved cards.',
                style: TextStyle(color: AppColors.warningFg)),
          ),
        ]),
      );
}

class _EmptyCard extends StatelessWidget {
  const _EmptyCard({required this.error, required this.onRetry});
  final String? error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final offline = error != null;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Icon(offline ? Icons.cloud_off : Icons.auto_stories_outlined,
                size: 36, color: AppColors.accent),
            const SizedBox(height: 12),
            Text(
              offline ? "Couldn't reach Jadavil" : 'No events on this day yet',
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 16,
                color: AppColors.onSurface,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              offline
                  ? 'Check your connection and try again. Days you have opened '
                      'before stay available offline.'
                  : 'Cards for this date appear here once the history tables '
                      'are seeded.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.onSurfaceMuted.withValues(alpha: 0.9)),
            ),
            if (offline) ...[
              const SizedBox(height: 12),
              OutlinedButton(onPressed: onRetry, child: const Text('Try again')),
            ],
          ],
        ),
      ),
    );
  }
}
