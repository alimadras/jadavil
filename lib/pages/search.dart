import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:jadavil/calendar/date_format.dart';
import 'package:jadavil/models/event.dart';
import 'package:jadavil/pages/event_detail.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/search_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/linen_background.dart';
import 'package:jadavil/widgets/year_scrubber.dart' show scrubberLabel;

/// Search by words, person, place, source and a date (any of day, month,
/// year, in the Western or Hijri calendar). Results run oldest to newest;
/// opening one lets the reader step to the previous / next result in time
/// ([SearchBrowser]). [initial] fills the form and searches at once (a
/// person, place or source tapped on an event page).
class SearchPage extends StatefulWidget {
  const SearchPage({super.key, this.initial});

  final SearchQuery? initial;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  late final _text = TextEditingController(text: widget.initial?.text);
  late final _person = TextEditingController(text: widget.initial?.person);
  late final _place = TextEditingController(text: widget.initial?.place);
  late final _source = TextEditingController(text: widget.initial?.source);
  late final _year = TextEditingController(text: widget.initial?.year?.toString());
  late bool _hijri = widget.initial?.hijri ?? false;
  late int? _month = widget.initial?.month;
  late int? _day = widget.initial?.day;
  late bool _fatimidOnly = widget.initial?.fatimidOnly ?? false;
  late bool _more = widget.initial != null &&
      (widget.initial!.person != null ||
          widget.initial!.place != null ||
          widget.initial!.source != null ||
          widget.initial!.year != null ||
          widget.initial!.month != null ||
          widget.initial!.day != null);
  SearchResults? _results;
  String? _formError;

  @override
  void initState() {
    super.initState();
    if (widget.initial != null && !widget.initial!.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _search());
    }
  }

  @override
  void dispose() {
    for (final c in [_text, _person, _place, _source, _year]) {
      c.dispose();
    }
    _results?.dispose();
    super.dispose();
  }

  int? get _yearValue {
    final t = _year.text.trim();
    if (t.isEmpty) return null;
    final y = int.tryParse(t);
    return y == null || y == 0 ? null : y;
  }

  SearchQuery get _query => SearchQuery(
        text: _text.text,
        person: _person.text,
        place: _place.text,
        source: _source.text,
        hijri: _hijri,
        year: _yearValue,
        month: _month,
        day: _day,
        fatimidOnly: _fatimidOnly && AuthService.instance.fatimidApproved,
      );

  Future<void> _search() async {
    FocusScope.of(context).unfocus();
    if (_year.text.trim().isNotEmpty && _yearValue == null) {
      setState(() => _formError = 'The year is a number: 1187, or -44 for 44 BCE.');
      return;
    }
    final q = _query;
    if (q.isEmpty) {
      setState(() => _formError = 'Type a word, or choose a person, place, source or date.');
      return;
    }
    final old = _results;
    final r = SearchResults(q);
    setState(() {
      _formError = null;
      _results = r;
    });
    old?.dispose();
    await r.start();
  }

  void _clear() {
    for (final c in [_text, _person, _place, _source, _year]) {
      c.clear();
    }
    final old = _results;
    setState(() {
      _month = null;
      _day = null;
      _fatimidOnly = false;
      _results = null;
      _formError = null;
    });
    old?.dispose();
  }

  InputDecoration _deco(String label, IconData icon) => InputDecoration(
        labelText: label,
        prefixIcon: Icon(icon, size: 20),
        isDense: true,
        border: const OutlineInputBorder(),
      );

  @override
  Widget build(BuildContext context) {
    final months = _hijri ? kHijriMonths : kWesternMonths;
    final maxDay = _hijri ? 30 : 31;
    return Scaffold(
      appBar: AppBar(title: const Text('Search')),
      body: LinenBackground(
        child: ListView(
          key: const ValueKey('search_list'),
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 32),
          children: [
            TextField(
              key: const ValueKey('search_text'),
              controller: _text,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _search(),
              decoration: _deco('Words in the title or story', Icons.search),
            ),
            const SizedBox(height: 4),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey('search_more_fields'),
                onPressed: () => setState(() => _more = !_more),
                icon: Icon(_more ? Icons.expand_less : Icons.tune, size: 18),
                label: Text(_more ? 'Fewer fields' : 'Person, place, source, date'),
              ),
            ),
            if (_more) ...[
              TextField(
                key: const ValueKey('search_person'),
                controller: _person,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _search(),
                decoration: _deco('Person', Icons.person_outline),
              ),
              const SizedBox(height: 8),
              TextField(
                key: const ValueKey('search_place'),
                controller: _place,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _search(),
                decoration: _deco('Place, country or region', Icons.place_outlined),
              ),
              const SizedBox(height: 8),
              TextField(
                key: const ValueKey('search_source'),
                controller: _source,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _search(),
                decoration: _deco('Source: book, author, site', Icons.menu_book_outlined),
              ),
              const SizedBox(height: 10),
              SegmentedButton<bool>(
                style: const ButtonStyle(visualDensity: VisualDensity(horizontal: -3, vertical: -3)),
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: false, label: Text('Gregorian')),
                  ButtonSegment(value: true, label: Text('Hijri')),
                ],
                selected: {_hijri},
                onSelectionChanged: (s) => setState(() {
                  _hijri = s.first;
                  if (_day != null && _day! > (_hijri ? 30 : 31)) _day = null;
                }),
              ),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                  flex: 3,
                  child: DropdownButtonFormField<int?>(
                    key: ValueKey('search_day_$_hijri'),
                    initialValue: _day,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Day', isDense: true, border: OutlineInputBorder()),
                    items: [
                      const DropdownMenuItem<int?>(value: null, child: Text('Any')),
                      for (var d = 1; d <= maxDay; d++) DropdownMenuItem<int?>(value: d, child: Text('$d')),
                    ],
                    onChanged: (v) => setState(() => _day = v),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 5,
                  child: DropdownButtonFormField<int?>(
                    key: ValueKey('search_month_$_hijri'),
                    initialValue: _month,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Month', isDense: true, border: OutlineInputBorder()),
                    items: [
                      const DropdownMenuItem<int?>(value: null, child: Text('Any')),
                      for (var m = 1; m <= 12; m++)
                        DropdownMenuItem<int?>(value: m, child: Text(months[m - 1], overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: (v) => setState(() => _month = v),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 4,
                  child: TextField(
                    key: const ValueKey('search_year'),
                    controller: _year,
                    keyboardType: const TextInputType.numberWithOptions(signed: true),
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(RegExp(r'^-?\d{0,5}')),
                    ],
                    decoration: InputDecoration(
                      labelText: _hijri ? 'Year AH' : 'Year',
                      helperText: _hijri ? '-N = N BH' : '-44 = 44 BCE',
                      isDense: true,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
              ]),
            ],
            ListenableBuilder(
              listenable: AuthService.instance,
              builder: (context, _) => AuthService.instance.fatimidApproved
                  ? Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: FilterChip(
                          key: const ValueKey('search_fatimid'),
                          avatar: const Icon(Icons.menu_book_outlined, size: 16),
                          label: const Text('Fatimid history only'),
                          selected: _fatimidOnly,
                          onSelected: (v) => setState(() => _fatimidOnly = v),
                        ),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
            if (_formError != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_formError!, style: const TextStyle(color: AppColors.disputedFg, fontSize: 13)),
              ),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(
                child: FilledButton.icon(
                  key: const ValueKey('search_go'),
                  onPressed: _search,
                  icon: const Icon(Icons.search, size: 18),
                  label: const Text('Search'),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(onPressed: _clear, child: const Text('Clear')),
            ]),
            const SizedBox(height: 14),
            if (_results != null) _ResultsView(results: _results!),
          ],
        ),
      ),
    );
  }
}

class _ResultsView extends StatelessWidget {
  const _ResultsView({required this.results});
  final SearchResults results;

  static const _errors = {
    'empty_search': 'Type a word, or choose a person, place, source or date.',
    'offline': "Couldn't reach Jadavil. Check the connection and search again.",
  };

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: results,
      builder: (context, _) {
        final r = results;
        if (r.loading && r.events.isEmpty) {
          return const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()));
        }
        if (r.error != null && r.events.isEmpty) {
          return Text(_errors[r.error] ?? 'Search failed (${r.error}).',
              style: const TextStyle(color: AppColors.onSurfaceMuted));
        }
        if (r.events.isEmpty) {
          return const Text('Nothing found. Try fewer words or another spelling.',
              key: ValueKey('search_none'), style: TextStyle(color: AppColors.onSurfaceMuted));
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('${r.total} result${r.total == 1 ? '' : 's'} · oldest first',
              key: const ValueKey('search_count'),
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.primary)),
          const SizedBox(height: 6),
          for (var i = 0; i < r.events.length; i++)
            _ResultTile(
              event: r.events[i],
              onTap: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => SearchBrowser(results: r, index: i),
              )),
            ),
          if (r.more)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: OutlinedButton(
                key: const ValueKey('search_load_more'),
                onPressed: r.loading ? null : r.loadMore,
                child: Text(r.loading ? 'Loading…' : 'Show more (${r.total - r.events.length} left)'),
              ),
            ),
        ]);
      },
    );
  }
}

class _ResultTile extends StatelessWidget {
  const _ResultTile({required this.event, required this.onTap});
  final HistEvent event;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final e = event;
    final where = e.place?.label;
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      child: InkWell(
        key: ValueKey('result_${e.id}'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(
              width: 76,
              child: Text(scrubberLabel(e),
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: AppColors.primary)),
            ),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(e.title, maxLines: 3, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13.5, height: 1.3, color: AppColors.onSurface)),
                if (where != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(where, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.5, color: AppColors.onSurfaceMuted)),
                  ),
              ]),
            ),
            if (e.section == 'fatimid')
              const Padding(
                padding: EdgeInsets.only(left: 6),
                child: Icon(Icons.menu_book_outlined, size: 16, color: AppColors.accent),
              ),
          ]),
        ),
      ),
    );
  }
}

/// One search result's event page, with ‹ previous / next › in time order
/// through the same results (fetching the next page when needed).
class SearchBrowser extends StatefulWidget {
  const SearchBrowser({super.key, required this.results, required this.index});
  final SearchResults results;
  final int index;

  @override
  State<SearchBrowser> createState() => _SearchBrowserState();
}

class _SearchBrowserState extends State<SearchBrowser> {
  late int _i = widget.index;

  Future<void> _next() async {
    final r = widget.results;
    if (_i + 1 >= r.events.length && r.more) await r.loadMore();
    if (!mounted) return;
    if (_i + 1 < r.events.length) setState(() => _i++);
  }

  void _prev() {
    if (_i > 0) setState(() => _i--);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.results,
      builder: (context, _) {
        final r = widget.results;
        final e = r.events[_i];
        final hasNext = _i + 1 < r.events.length || r.more;
        return EventDetailPage(
          key: ValueKey('browse_${e.id}'),
          event: e,
          bottomBar: SafeArea(
            child: Container(
              decoration: const BoxDecoration(
                color: AppColors.surface,
                border: Border(top: BorderSide(color: AppColors.divider)),
              ),
              padding: const EdgeInsets.fromLTRB(4, 4, 4, 4),
              child: Row(children: [
                TextButton.icon(
                  key: const ValueKey('browse_prev'),
                  onPressed: _i > 0 ? _prev : null,
                  icon: const Icon(Icons.chevron_left),
                  label: const Text('Earlier'),
                ),
                Expanded(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text('${_i + 1} of ${r.total}',
                        key: const ValueKey('browse_pos'),
                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                    Text(r.query.describe,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11, color: AppColors.onSurfaceMuted)),
                  ]),
                ),
                Directionality(
                  textDirection: TextDirection.rtl,
                  child: TextButton.icon(
                    key: const ValueKey('browse_next'),
                    onPressed: hasNext && !r.loading ? _next : null,
                    icon: const Icon(Icons.chevron_left),
                    label: const Text('Later'),
                  ),
                ),
              ]),
            ),
          ),
        );
      },
    );
  }
}
