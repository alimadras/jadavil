import 'dart:async';

import 'package:flutter/material.dart';

import 'package:jadavil/calendar/date_format.dart';
import 'package:jadavil/calendar/hijri.dart';
import 'package:jadavil/models/event.dart';
import 'package:jadavil/pages/event_detail.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/personal/personal_rank.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/home_place_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/date_badge.dart';
import 'package:jadavil/widgets/event_card.dart';
import 'package:jadavil/widgets/hijri_date_picker.dart';
import 'package:jadavil/widgets/quick_engage.dart';
import 'package:jadavil/pages/latest.dart';
import 'package:jadavil/pages/search.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/widgets/top_cards.dart';
import 'package:jadavil/widgets/year_scrubber.dart';

/// "This day in history": the day's dual date, the Western/Hijri basis
/// toggle, day stepping, a date picker (Gregorian or Hijri), category
/// filter and the cards. Cards come from the local cache at once and from
/// the server when the cache is missing or stale (see
/// [SyncService.loadDay]); pull to force a refresh.
///
/// The default view is a **deck**: one card at a time with the call to
/// action under it (interesting / not interesting, plus translate, I was
/// there, not true, other date). Marking moves on to the next unmarked
/// card; a progress bar counts the day's marks. The list view shows the
/// whole day at once. Everything else (comments, sources, stars) is on the
/// event page.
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

  /// The reader's relevance mark per event id (from the local `mine` rows).
  Map<int, int> _marks = const {};
  bool _listView = false;

  /// Only the gated Fatimid events (approved readers, main Today page).
  bool _fatimidOnly = false;

  /// How many of the day's most relevant events the small tiles show.
  static const topCount = 20;
  final _deck = PageController();
  int _page = 0;
  bool _loading = true;
  String? _error;
  int _generation = 0;

  /// What the reader's marks and country say they like (personal ranking).
  ReaderProfile _profile = ReaderProfile();

  /// The newest entries, for the "New in Jadavil" strip (online only).
  List<HistEvent> _latest = const [];

  final _calendar = CalendarService.instance.calendar;
  final _basis = CalendarService.instance.todayBasis;

  @override
  void initState() {
    super.initState();
    _calendar.addListener(_load);
    _basis.addListener(_load);
    DBHelper.instance.changes.addListener(_requery);
    HomePlaceService.instance.choice.addListener(_rebuildProfile);
    _load();
    _loadLatest();
    _rebuildProfileNow();
  }

  Future<void> _loadLatest() async {
    try {
      final p = await SyncService.instance.loadLatest(
          limit: 10, sections: widget.section == null ? null : [widget.section!]);
      if (mounted) setState(() => _latest = p.events);
    } catch (_) {
      // Offline: the strip just stays hidden.
    }
  }

  /// Re-learn the reader's taste from every mark on this phone (gathered:
  /// marking several cards quickly re-learns once).
  Timer? _profileTimer;

  void _rebuildProfile() {
    _profileTimer?.cancel();
    _profileTimer = Timer(const Duration(milliseconds: 400), _rebuildProfileNow);
  }

  Future<void> _rebuildProfileNow() async {
    final marks = await DBHelper.instance.relevanceMarks();
    final events = await DBHelper.instance.eventsByIds(marks.keys);
    final home = HomePlaceService.instance.place;
    if (!mounted) return;
    setState(() => _profile = ReaderProfile.build(
        marks: marks, markedEvents: events, homeCountry: home?.$1, homeRegion: home?.$2));
  }

  void _openLatest() => Navigator.of(context)
      .push(MaterialPageRoute(builder: (_) => LatestPage(section: widget.section)));

  @override
  void dispose() {
    _calendar.removeListener(_load);
    _basis.removeListener(_load);
    DBHelper.instance.changes.removeListener(_requery);
    _requeryTimer?.cancel();
    _profileTimer?.cancel();
    HomePlaceService.instance.choice.removeListener(_rebuildProfile);
    _deck.dispose();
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
    final events = _inSection(res.events);
    final marks = await _readMarks(events);
    if (!mounted || gen != _generation) return;
    setState(() {
      _events = events;
      _marks = marks;
      _error = res.error;
      _loading = false;
    });
    _jumpToFirstUnmarked();
  }

  /// The reader's relevance marks on these events: one query for all of
  /// them (a day can be hundreds of cards).
  Future<Map<int, int>> _readMarks(List<HistEvent> events) async {
    final all = await DBHelper.instance.relevanceMarks();
    return {
      for (final e in events)
        if (all[e.id] != null) e.id: all[e.id]!,
    };
  }

  /// The cards in view. The deck runs through time (observances first, then
  /// oldest to newest) so the year scrubber under it can jump straight to a
  /// year; the list keeps the server's order (selected, then relevance).
  List<HistEvent> get _shown {
    final key = (_events, _filter, _fatimidFilter, _listView);
    if (_shownKey != key) {
      final l = _all;
      // The deck holds the whole day (after the filters): every card can be marked.
      _shownCache = _listView ? l : ([...l]..sort(compareChronological));
      _shownKey = key;
    }
    return _shownCache;
  }

  // _shown and the personal ranking are worked out once per change of their
  // inputs, not on every frame of a swipe (a day can be hundreds of cards).
  Object? _shownKey;
  List<HistEvent> _shownCache = const [];
  Object? _topKey;
  List<HistEvent> _topCache = const [];

  /// The tiles under the card [except]: the ranking is computed once (one
  /// more than needed), then the card in view is left out.
  List<HistEvent> _topFor(List<HistEvent> shown, int except) {
    final key = (shown, _profile, _marks);
    if (_topKey != key) {
      _topCache = personalTop(shown, _profile, marks: _marks, count: topCount + 1);
      _topKey = key;
    }
    final out = <HistEvent>[];
    var general = 0;
    for (final e in _topCache) {
      if (e.id == except) continue;
      if (e.section != 'fatimid') {
        if (general == topCount) break;
        general++;
      }
      out.add(e);
    }
    return out;
  }

  bool get _fatimidFilter =>
      _fatimidOnly && widget.section == null && AuthService.instance.fatimidApproved;

  /// The day after the category and Fatimid-only filters.
  List<HistEvent> get _all => [
        for (final e in _events)
          if ((_filter == null || e.category == _filter) && (!_fatimidFilter || e.section == 'fatimid')) e,
      ];

  void _jumpToFirstUnmarked() {
    final shown = _shown;
    final i = shown.indexWhere((e) => !_marks.containsKey(e.id));
    _page = i < 0 ? 0 : i;
    if (_deck.hasClients) _deck.jumpToPage(_page);
  }

  /// After a mark: the next unmarked card after this one (or before it),
  /// else the "all marked" page at the end.
  void _onMarked(HistEvent e, int score) {
    setState(() => _marks = {..._marks, e.id: score});
    _rebuildProfile();
    final shown = _shown;
    final here = shown.indexWhere((x) => x.id == e.id);
    var next = -1;
    for (var k = 1; k <= shown.length; k++) {
      final j = (here + k) % shown.length;
      if (!_marks.containsKey(shown[j].id)) {
        next = j;
        break;
      }
    }
    _goTo(next < 0 ? shown.length : next);
  }

  /// To card [i]: a short slide to a neighbour, a cut further away (an
  /// animation would build every card in between, and a day is hundreds).
  void _goTo(int i) {
    if (!_deck.hasClients) return;
    if ((i - _page).abs() <= 2) {
      _deck.animateToPage(i, duration: const Duration(milliseconds: 280), curve: Curves.easeOutCubic);
    } else {
      _deck.jumpToPage(i);
    }
  }

  Future<void> _pickDate() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const ListTile(title: Text('Go to a date', style: TextStyle(fontWeight: FontWeight.w700))),
          ListTile(
            key: const ValueKey('pick_gregorian'),
            leading: const Icon(Icons.calendar_month_outlined),
            title: const Text('Gregorian date'),
            onTap: () => Navigator.pop(c, 'western'),
          ),
          ListTile(
            key: const ValueKey('pick_hijri'),
            leading: const Icon(Icons.nightlight_outlined),
            title: const Text('Hijri date'),
            onTap: () => Navigator.pop(c, 'hijri'),
          ),
          const Divider(height: 1),
          ListTile(
            key: const ValueKey('pick_search'),
            leading: const Icon(Icons.search),
            title: const Text('Search events…'),
            subtitle: const Text('By words, person, place, source or year'),
            onTap: () => Navigator.pop(c, 'search'),
          ),
        ]),
      ),
    );
    if (choice == null || !mounted) return;
    if (choice == 'search') {
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SearchPage()));
      return;
    }
    int? jdn;
    if (choice == 'western') {
      final w = jdnToWestern(_jdn);
      final initial = DateTime(w.year.clamp(1600, 2200), w.month, w.day.clamp(1, 28));
      final picked = await showDatePicker(
        context: context,
        initialDate: initial,
        firstDate: DateTime(1600),
        lastDate: DateTime(2200, 12, 31),
        helpText: 'Events on this day, in every year',
      );
      if (picked != null) jdn = jdnOfDateTime(picked);
    } else {
      final h = _calendar.value.fromJdn(_jdn);
      final picked = await showHijriDatePicker(context, calendar: _calendar.value, initial: h);
      if (picked != null) jdn = _calendar.value.toJdn(picked.year, picked.month, picked.day);
    }
    if (jdn == null || !mounted) return;
    _offset = jdn - jdnOfDateTime(DateTime.now());
    final basis = choice == 'hijri' ? TodayBasis.hijri : TodayBasis.western;
    if (_basis.value != basis) {
      await CalendarService.instance.setTodayBasis(basis); // reloads through the listener
    } else {
      _load();
    }
  }

  /// Cache changed underneath (sync, a mark and its queue): re-read without
  /// touching the network. A mark writes several times in a row, so changes
  /// are gathered for a moment and read once; one re-read runs at a time.
  Timer? _requeryTimer;
  bool _requerying = false;
  bool _requeryAgain = false;

  void _requery() {
    _requeryTimer?.cancel();
    _requeryTimer = Timer(const Duration(milliseconds: 250), _runRequery);
  }

  Future<void> _runRequery() async {
    if (_requerying) {
      _requeryAgain = true;
      return;
    }
    _requerying = true;
    try {
      await _requeryNow();
    } finally {
      _requerying = false;
    }
    if (_requeryAgain && mounted) {
      _requeryAgain = false;
      _requery();
    }
  }

  Future<void> _requeryNow() async {
    if (_loading) return;
    final gen = _generation;
    final (m, d) = _monthDay;
    final events = _inSection(await DBHelper.instance.eventsOnDay(_dayBasis, m, d));
    final marks = await _readMarks(events);
    if (!mounted || gen != _generation) return;
    setState(() {
      _events = events;
      _marks = marks;
    });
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
    final shown = _shown;
    final counts = <EventCategory, int>{};
    for (final e in _events) {
      counts[e.category] = (counts[e.category] ?? 0) + 1;
    }
    final marked = shown.where((e) => _marks.containsKey(e.id)).length;
    final fatimidCount = _events.where((e) => e.section == 'fatimid').length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
          child: Row(children: [
            IconButton(
              tooltip: 'Previous day',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.chevron_left),
              onPressed: () => _step(-1),
            ),
            Expanded(child: Center(child: DateBadge(jdn: _jdn))),
            IconButton(
              tooltip: 'Next day',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.chevron_right),
              onPressed: () => _step(1),
            ),
            IconButton(
              key: const ValueKey('today_pick_date'),
              tooltip: 'Go to a date',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.event_outlined),
              onPressed: _pickDate,
            ),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(children: [
            ValueListenableBuilder<TodayBasis>(
              valueListenable: _basis,
              builder: (context, basis, _) => SegmentedButton<TodayBasis>(
                style: const ButtonStyle(
                  visualDensity: VisualDensity(horizontal: -3, vertical: -3),
                  textStyle: WidgetStatePropertyAll(TextStyle(fontSize: 12)),
                ),
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: TodayBasis.western, label: Text('Gregorian')),
                  ButtonSegment(value: TodayBasis.hijri, label: Text('Hijri')),
                ],
                selected: {basis},
                onSelectionChanged: (s) => CalendarService.instance.setTodayBasis(s.first),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(child: _DayCaption(basis: _dayBasis, monthDay: _monthDay)),
            if (_offset != 0)
              IconButton(
                tooltip: 'Back to today',
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  _offset = 0;
                  _load();
                },
                icon: const Icon(Icons.today, size: 20),
              ),
            IconButton(
              key: ValueKey(_listView ? 'today_view_deck' : 'today_view_list'),
              tooltip: _listView ? 'One card at a time' : 'Show all as a list',
              visualDensity: VisualDensity.compact,
              onPressed: () => setState(() {
                _listView = !_listView;
                if (!_listView) WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToFirstUnmarked());
              }),
              icon: Icon(_listView ? Icons.style_outlined : Icons.view_agenda_outlined, size: 20),
            ),
          ]),
        ),
        if (_events.isNotEmpty)
          SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                if (widget.section == null && AuthService.instance.fatimidApproved && fatimidCount > 0)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: FilterChip(
                      key: const ValueKey('today_fatimid_only'),
                      avatar: const Icon(Icons.menu_book_outlined, size: 16),
                      label: Text('Fatimid only · $fatimidCount', style: const TextStyle(fontSize: 12)),
                      visualDensity: VisualDensity.compact,
                      selected: _fatimidOnly,
                      onSelected: (v) => setState(() {
                        _fatimidOnly = v;
                        WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToFirstUnmarked());
                      }),
                    ),
                  ),
                _filterChip(null, 'All', _events.length),
                for (final c in EventCategory.values)
                  if ((counts[c] ?? 0) > 0) _filterChip(c, '${c.label}s', counts[c]!),
              ],
            ),
          ),
        if (_events.isNotEmpty && !_listView)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
            child: Row(children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    key: const ValueKey('today_progress'),
                    value: shown.isEmpty ? 0 : marked / shown.length,
                    minHeight: 6,
                    backgroundColor: AppColors.divider,
                    color: AppColors.accent,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Text('$marked of ${shown.length} marked',
                  key: const ValueKey('today_marked'),
                  style: const TextStyle(fontSize: 12, color: AppColors.onSurfaceMuted)),
            ]),
          ),
        if (_error != null && _events.isNotEmpty) const _OfflineBanner(),
        Expanded(
          child: LayoutBuilder(builder: (context, box) {
            final deck = RefreshIndicator(
              onRefresh: () => _load(force: true),
              child: _body(shown, marked),
            );
            if (_listView || shown.isEmpty) return deck;
            // The tiles sit under the deck, outside the swiping card: a swipe
            // moves only the card, and the tiles scroll on their own.
            return Column(children: [
              Expanded(child: deck),
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: box.maxHeight * 0.45),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                  child: _strips(shown),
                ),
              ),
            ]);
          }),
        ),
        if (!_listView && shown.length > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: YearScrubber(
              key: const ValueKey('year_scrubber'),
              events: shown,
              marked: _marks.keys.toSet(),
              index: _page.clamp(0, shown.length - 1),
              onChanged: (i) {
                if (_deck.hasClients) _deck.jumpToPage(i);
              },
            ),
          ),
      ],
    );
  }

  /// Most relevant + New in Jadavil for the card in view.
  Widget _strips(List<HistEvent> shown) {
    final current = _page >= 0 && _page < shown.length ? shown[_page] : null;
    void open(HistEvent e) =>
        Navigator.of(context).push(MaterialPageRoute(builder: (_) => EventDetailPage(event: e)));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      TopRelevantStrip(
        events: _topFor(shown, current?.id ?? -1),
        marked: _marks.keys.toSet(),
        onTap: (t) {
          final j = shown.indexWhere((x) => x.id == t.id);
          if (j >= 0) _goTo(j);
        },
      ),
      LatestStrip(
        events: _latest,
        marked: _marks.keys.toSet(),
        onTap: (t) {
          final j = shown.indexWhere((x) => x.id == t.id);
          if (j >= 0) {
            _goTo(j);
          } else {
            open(t);
          }
        },
        onSeeAll: _openLatest,
      ),
    ]);
  }

  Widget _body(List<HistEvent> shown, int marked) {
    if (_events.isEmpty || shown.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (_loading && _events.isEmpty)
            const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))
          else
            _EmptyCard(error: _error, onRetry: () => _load(force: true)),
        ],
      );
    }
    void open(HistEvent e) =>
        Navigator.of(context).push(MaterialPageRoute(builder: (_) => EventDetailPage(event: e)));
    if (_listView) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 32),
        children: [
          for (final e in shown)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: EventCard(event: e, compact: true, onTap: () => open(e)),
            ),
        ],
      );
    }
    return PageView.builder(
      key: const ValueKey('today_deck'),
      controller: _deck,
      itemCount: shown.length + 1,
      onPageChanged: (i) => setState(() => _page = i),
      itemBuilder: (context, i) {
        if (i == shown.length) {
          return _DeckEnd(
            marked: marked,
            total: shown.length,
            onRestart: () => _goTo(0),
          );
        }
        final e = shown[i];
        return SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            EventCard(
              key: ValueKey('deck_card_${e.id}'),
              event: e,
              compact: true,
              onTap: () => open(e),
              footer: QuickEngage(event: e, onMarked: (s) => _onMarked(e, s)),
            ),
            Row(children: [
              Text('${i + 1} / ${shown.length}', style: const TextStyle(fontSize: 12, color: AppColors.onSurfaceMuted)),
              const SizedBox(width: 8),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    key: ValueKey('deck_details_${e.id}'),
                    onPressed: () => open(e),
                    icon: const Icon(Icons.forum_outlined, size: 16),
                    label: const Text('Details & comments',
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5)),
                  ),
                ),
              ),
            ]),
          ]),
        );
      },
    );
  }

  Widget _filterChip(EventCategory? c, String label, int n) => Padding(
        padding: const EdgeInsets.only(right: 6),
        child: ChoiceChip(
          label: Text('$label · $n', style: const TextStyle(fontSize: 12)),
          visualDensity: VisualDensity.compact,
          selected: _filter == c,
          onSelected: (_) => setState(() {
            _filter = c;
            WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToFirstUnmarked());
          }),
        ),
      );
}

/// The page after the last card.
class _DeckEnd extends StatelessWidget {
  const _DeckEnd({required this.marked, required this.total, required this.onRestart});
  final int marked, total;
  final VoidCallback onRestart;

  @override
  Widget build(BuildContext context) {
    final done = marked >= total;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(24),
      children: [
        Card(
          key: const ValueKey('deck_end'),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(children: [
              Icon(done ? Icons.task_alt : Icons.style_outlined, size: 40, color: AppColors.accent),
              const SizedBox(height: 10),
              Text(done ? 'All $total cards marked' : '$marked of $total marked',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: AppColors.onSurface)),
              const SizedBox(height: 6),
              Text(
                done
                    ? 'Thank you. Come back tomorrow for a new day of history.'
                    : 'Some cards are still waiting for your mark.',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 13, color: AppColors.onSurfaceMuted),
              ),
              const SizedBox(height: 12),
              OutlinedButton(onPressed: onRestart, child: Text(done ? 'Look again' : 'Back to the first card')),
            ]),
          ),
        ),
      ],
    );
  }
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
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 11.5, color: AppColors.onSurfaceMuted),
    );
  }
}

class _OfflineBanner extends StatelessWidget {
  const _OfflineBanner();

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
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
