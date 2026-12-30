import 'dart:async';

import 'package:flutter/material.dart';

import 'package:jadavil/calendar/date_format.dart';
import 'package:jadavil/data/point_rules.dart';
import 'package:jadavil/models/event.dart';
import 'package:jadavil/services/chronology_service.dart';
import 'package:jadavil/services/lookup_service.dart';
import 'package:jadavil/services/search_service.dart';
import 'package:jadavil/theme.dart';

/// "15 Rajab 300 AH", "c. 1500", "March 44 BCE" from an engage `date` map.
String formatEngageDate(Map<String, dynamic> d) {
  final hijri = d['calendar'] == 'hijri';
  final y = (d['year'] as num).toInt();
  final year = hijri ? '$y AH' : (y <= 0 ? '${1 - y} BCE' : '$y');
  final m = (d['month'] as num?)?.toInt();
  final day = (d['day'] as num?)?.toInt();
  final months = hijri ? kHijriMonths : kWesternMonths;
  return switch (d['precision']) {
    'day' when m != null && day != null => '$day ${months[m - 1]} $year',
    'month' when m != null => '${months[m - 1]} $year',
    'approximate' => 'c. $year',
    _ => year,
  };
}

/// Bottom sheets that collect an engagement's fields. Each returns the
/// `engage` item fields, or null when cancelled. Validation mirrors the
/// server (`_jadavil_engage.php`), which has the last word.

Future<T?> _sheet<T>(BuildContext context, Widget child) => showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.scaffold,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (context) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
            child: child,
          ),
        ),
      ),
    );

String? _trimOrNull(String s) {
  final t = s.trim();
  return t.isEmpty ? null : t;
}

/// http(s) URL or empty.
String? _urlError(String s) {
  final t = s.trim();
  if (t.isEmpty) return null;
  return RegExp(r'^https?://\S+$', caseSensitive: false).hasMatch(t)
      ? null
      : 'Use a full http(s) link';
}

class _SheetTitle extends StatelessWidget {
  const _SheetTitle(this.title, this.subtitle);
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          Text(subtitle, style: const TextStyle(color: AppColors.onSurfaceMuted)),
          const SizedBox(height: 12),
        ],
      );
}

/// Source title + optional link, shared by the correction sheet's fields.
class _SourceFields extends StatelessWidget {
  const _SourceFields({required this.title, required this.url, required this.required});
  final TextEditingController title;
  final TextEditingController url;
  final bool required;

  @override
  Widget build(BuildContext context) => Column(children: [
        TextFormField(
          key: const ValueKey('source_title'),
          controller: title,
          maxLength: 300,
          decoration: InputDecoration(
            labelText: required ? 'Source (book, article, document)' : 'Source (optional)',
          ),
          validator: (v) =>
              required && (v == null || v.trim().isEmpty) ? 'A source is required' : null,
        ),
        TextFormField(
          key: const ValueKey('source_url'),
          controller: url,
          maxLength: 500,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(labelText: 'Link (optional)'),
          validator: (v) => _urlError(v ?? ''),
        ),
      ]);
}

Map<String, Object?>? _source(TextEditingController title, TextEditingController url) {
  final t = _trimOrNull(title.text);
  if (t == null) return null;
  return {'title': t, if (_trimOrNull(url.text) != null) 'url': url.text.trim()};
}

/// What the reader corrects on an event: the title, the date or the place
/// (a missing place is added the same way). Returns the `correction` item
/// fields ({field, title | date | place, source?, note?}), or null. The
/// title and the date need a source; a place does not (readers often just
/// know it). Several readers backing the same value apply it to the event;
/// the original stays visible.
///
/// [editing] is one of the reader's own proposals (as `proposals` lists
/// it): the sheet opens on its field with its value filled in, the field
/// can't change, and a person comes back with `replaces` (people have one
/// proposal each, so the fix must say which; any other field is one per
/// reader and a re-send replaces it anyway).
Future<Map<String, Object?>?> showCorrectionSheet(BuildContext context,
    {required HistEvent event, CorrectionField? field, Map<String, dynamic>? editing}) {
  return _sheet(context, _CorrectionForm(event: event, initial: field, editing: editing));
}

class _CorrectionForm extends StatefulWidget {
  const _CorrectionForm({required this.event, this.initial, this.editing});
  final HistEvent event;
  final CorrectionField? initial;
  final Map<String, dynamic>? editing;

  @override
  State<_CorrectionForm> createState() => _CorrectionFormState();
}

class _CorrectionFormState extends State<_CorrectionForm> {
  final _form = GlobalKey<FormState>();
  late CorrectionField _field = CorrectionField.parse(widget.editing?['field'] as String?) ??
      widget.initial ??
      (widget.event.needsLocation && widget.event.place == null ? CorrectionField.place : CorrectionField.title);

  // title
  late final _title = TextEditingController(text: widget.event.title);

  // date
  String _calendar = 'western';
  DatePrecision _precision = DatePrecision.day;
  bool _bce = false;
  late final _year = TextEditingController(text: widget.event.date.displayYear?.abs().toString() ?? '');
  late int _month = widget.event.date.month;
  late final _day = TextEditingController(text: '${widget.event.date.day}');

  // place: picked from the search, or suggested new
  final _placeName = TextEditingController();
  final _country = TextEditingController();
  final _area = TextEditingController();
  final _placeQuery = TextEditingController();
  List<PlaceHit>? _placeHits;
  PlaceHit? _placePick;
  bool _placeNew = false;

  // person: the same
  final _personQuery = TextEditingController();
  final _personName = TextEditingController();
  final _personDesc = TextEditingController();
  List<PersonHit>? _personHits;
  PersonHit? _personPick;
  bool _personNew = false;

  bool _searching = false;
  String? _searchError; // the search failed (offline)
  String? _pickError; // saved without a pick

  final _srcTitle = TextEditingController(), _srcUrl = TextEditingController();
  final _note = TextEditingController();

  @override
  void initState() {
    super.initState();
    _bce = (widget.event.date.displayYear ?? 1) < 0;
    final ed = widget.editing;
    if (ed != null) _prefill(ed);
  }

  /// Fill the form from one of the reader's proposals.
  void _prefill(Map<String, dynamic> p) {
    final v = (p['value'] as Map? ?? const {}).cast<String, dynamic>();
    final src = (p['source'] as Map?)?.cast<String, dynamic>();
    _srcTitle.text = src?['title'] as String? ?? '';
    _srcUrl.text = src?['url'] as String? ?? '';
    _note.text = p['note'] as String? ?? '';
    switch (_field) {
      case CorrectionField.title:
        _title.text = v['title'] as String? ?? _title.text;
      case CorrectionField.date:
        final d = (v['date'] as Map?)?.cast<String, dynamic>();
        if (d == null) break;
        _calendar = d['calendar'] as String? ?? 'western';
        _precision = DatePrecision.values.firstWhere((x) => x.name == d['precision'], orElse: () => DatePrecision.day);
        final y = (d['year'] as num?)?.toInt() ?? 1;
        _bce = _calendar == 'western' && y <= 0;
        _year.text = '${_bce ? 1 - y : y}';
        _month = (d['month'] as num?)?.toInt() ?? 1;
        _day.text = '${(d['day'] as num?)?.toInt() ?? 1}';
      case CorrectionField.place:
        final id = (v['place_id'] as num?)?.toInt();
        if (id != null) {
          _placePick = PlaceHit(id: id, name: v['name'] as String? ?? '', area: v['area'] as String?,
              country: v['country'] as String?);
        } else {
          _placeNew = true;
          _placeName.text = v['name'] as String? ?? '';
          _country.text = v['country'] as String? ?? '';
          _area.text = v['area'] as String? ?? '';
        }
      case CorrectionField.person:
        final id = (v['person_id'] as num?)?.toInt();
        if (id != null) {
          _personPick = PersonHit(id: id, name: v['name'] as String? ?? '', description: v['description'] as String?);
        } else {
          _personNew = true;
          _personName.text = v['name'] as String? ?? '';
          _personDesc.text = v['description'] as String? ?? '';
        }
    }
  }

  bool get _hijri => _calendar == 'hijri';
  bool get _needsMonth => _precision == DatePrecision.day || _precision == DatePrecision.month;
  bool get _dated => !widget.event.date.recurring;
  bool get _addingPlace => widget.event.place == null;
  List<String> get _months => _hijri ? kHijriMonths : kWesternMonths;

  String get _subtitle => switch (_field) {
        CorrectionField.title => 'Propose a better title. When enough readers agree, the event shows it.',
        CorrectionField.date => 'If a source puts this on another date, give the date and the source.',
        CorrectionField.place => _addingPlace
            ? 'Where did this happen? Find the place, or suggest it if it is not in Jadavil yet. '
                'When enough readers agree, the event gets this place.'
            : 'Where did this really happen? Find the place, or suggest it if it is not in Jadavil yet. '
                'When enough readers agree, the event moves there.',
        CorrectionField.person => 'Who took part? Find the person, or suggest them if they are not in Jadavil yet. '
            'When enough readers agree, they are added to the event.',
      };

  Future<void> _lookup() async {
    final person = _field == CorrectionField.person;
    final q = (person ? _personQuery : _placeQuery).text.trim();
    if (q.isEmpty) return;
    setState(() {
      _searching = true;
      _searchError = null;
    });
    try {
      if (person) {
        final hits = await LookupService.instance.people(q);
        final on = {for (final p in widget.event.people) p.id};
        if (mounted) setState(() => _personHits = [for (final h in hits) if (!on.contains(h.id)) h]);
      } else {
        final hits = await LookupService.instance.places(q);
        if (mounted) setState(() => _placeHits = [for (final h in hits) if (h.id != widget.event.place?.id) h]);
      }
    } catch (_) {
      if (mounted) setState(() => _searchError = 'Search needs a connection. You can still suggest a new one.');
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  /// Search box, results to pick from, and *suggest a new one*. [prefix]
  /// keys the widgets: `<prefix>_query`, `_search`, `_pick_<id>`, `_new`.
  List<Widget> _picker<T>({
    required String prefix,
    required String hint,
    required TextEditingController query,
    required List<T>? hits,
    required T? picked,
    required bool suggesting,
    required int Function(T) id,
    required String Function(T) title,
    required String? Function(T) subtitle,
    required ValueChanged<T?> onPick,
    required ValueChanged<bool> onSuggest,
    required String newLabel,
    required List<Widget> newFields,
  }) {
    if (picked != null) {
      return [
        Card(
          margin: const EdgeInsets.symmetric(vertical: 4),
          child: ListTile(
            key: ValueKey('${prefix}_picked'),
            leading: const Icon(Icons.check_circle, color: AppColors.accent),
            title: Text(title(picked)),
            subtitle: subtitle(picked) == null ? null : Text(subtitle(picked)!),
            trailing: TextButton(onPressed: () => onPick(null), child: const Text('Change')),
          ),
        ),
      ];
    }
    if (suggesting) {
      return [
        ...newFields,
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => onSuggest(false),
            icon: const Icon(Icons.search, size: 18),
            label: const Text('Search again'),
          ),
        ),
      ];
    }
    return [
      Row(children: [
        Expanded(
          child: TextField(
            key: ValueKey('${prefix}_query'),
            controller: query,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(labelText: hint),
            onSubmitted: (_) => _lookup(),
          ),
        ),
        IconButton(
          key: ValueKey('${prefix}_search'),
          tooltip: 'Search',
          onPressed: _searching ? null : _lookup,
          icon: _searching
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.search),
        ),
      ]),
      if (_searchError != null)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(_searchError!, style: const TextStyle(color: AppColors.onSurfaceMuted, fontSize: 12.5)),
        ),
      if (hits != null && hits.isEmpty)
        const Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text('Nothing found in Jadavil.', style: TextStyle(color: AppColors.onSurfaceMuted, fontSize: 12.5)),
        ),
      for (final h in hits ?? <T>[])
        ListTile(
          key: ValueKey('${prefix}_pick_${id(h)}'),
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.add_circle_outline, color: AppColors.primary),
          title: Text(title(h)),
          subtitle: subtitle(h) == null ? null : Text(subtitle(h)!, maxLines: 2, overflow: TextOverflow.ellipsis),
          onTap: () => onPick(h),
        ),
      if (_pickError != null)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(_pickError!, style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: 12.5)),
        ),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          key: ValueKey('${prefix}_new'),
          onPressed: () => onSuggest(true),
          icon: const Icon(Icons.add, size: 18),
          label: Text(newLabel),
        ),
      ),
    ];
  }

  Map<String, Object?> _value() {
    switch (_field) {
      case CorrectionField.title:
        return {'title': _title.text.trim()};
      case CorrectionField.date:
        final y = int.parse(_year.text.trim());
        // Astronomical years: 1 BCE is 0 (the server's convention).
        return {
          'date': {
            'calendar': _calendar,
            'year': _bce ? 1 - y : y,
            if (_needsMonth) 'month': _month,
            if (_precision == DatePrecision.day) 'day': int.parse(_day.text.trim()),
            'precision': _precision.name,
          },
        };
      case CorrectionField.place:
        if (_placePick != null) return {'place': {'id': _placePick!.id}};
        return {
          'place': {
            'name': _placeName.text.trim(),
            if (_trimOrNull(_country.text) != null) 'country': _country.text.trim(),
            if (_trimOrNull(_area.text) != null) 'area': _area.text.trim(),
          },
        };
      case CorrectionField.person:
        if (_personPick != null) return {'person': {'id': _personPick!.id}};
        return {
          'person': {
            'name': _personName.text.trim(),
            if (_trimOrNull(_personDesc.text) != null) 'description': _personDesc.text.trim(),
          },
        };
    }
  }

  /// Place or person: one was picked or a new one is being suggested.
  bool get _picked => switch (_field) {
        CorrectionField.place => _placePick != null || _placeNew,
        CorrectionField.person => _personPick != null || _personNew,
        _ => true,
      };

  @override
  Widget build(BuildContext context) {
    final e = widget.event;
    return Form(
      key: _form,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _SheetTitle(
            switch (_field) {
              _ when widget.editing != null => 'Edit your proposal',
              CorrectionField.place when _addingPlace => 'Add the place',
              CorrectionField.person => 'Add a person',
              _ => 'Suggest a correction',
            },
            _subtitle),
        SegmentedButton<CorrectionField>(
          key: const ValueKey('correction_field'),
          segments: [
            const ButtonSegment(value: CorrectionField.title, label: Text('Title')),
            ButtonSegment(value: CorrectionField.date, label: const Text('Date'), enabled: _dated),
            const ButtonSegment(value: CorrectionField.place, label: Text('Place')),
            const ButtonSegment(value: CorrectionField.person, label: Text('Person')),
          ],
          showSelectedIcon: false,
          selected: {_field},
          // Editing a proposal keeps its field.
          onSelectionChanged: widget.editing != null ? null : (s) => setState(() {
            _field = s.first;
            _pickError = null;
            _searchError = null;
          }),
        ),
        const SizedBox(height: 10),
        if (_field == CorrectionField.title) ...[
          Text('Now: ${e.title}', style: const TextStyle(color: AppColors.onSurfaceMuted, fontSize: 12.5)),
          TextFormField(
            key: const ValueKey('corr_title'),
            controller: _title,
            maxLength: 255,
            maxLines: 3,
            minLines: 1,
            decoration: const InputDecoration(labelText: 'Correct title'),
            validator: (v) {
              final t = (v ?? '').trim();
              if (t.length < 3) return 'Write the title';
              if (t.toLowerCase().replaceAll(RegExp(r'\s+'), ' ') ==
                  e.title.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ')) {
                return 'That is the title already';
              }
              return null;
            },
          ),
        ],
        if (_field == CorrectionField.date) ..._dateFields(),
        if (_field == CorrectionField.place) ...[
          if (!_addingPlace)
            Text('Now: ${e.place!.label}', style: const TextStyle(color: AppColors.onSurfaceMuted, fontSize: 12.5)),
          ..._picker<PlaceHit>(
            prefix: 'place',
            hint: 'Find the place (city, town, site)',
            query: _placeQuery,
            hits: _placeHits,
            picked: _placePick,
            suggesting: _placeNew,
            id: (h) => h.id,
            title: (h) => h.label,
            subtitle: (h) => h.events == 1 ? '1 event' : '${h.events} events',
            onPick: (h) => setState(() {
              _placePick = h;
              _pickError = null;
            }),
            onSuggest: (on) => setState(() {
              _placeNew = on;
              _pickError = null;
              if (on && _placeName.text.isEmpty) _placeName.text = _placeQuery.text.trim();
            }),
            newLabel: 'Not in the list? Suggest a new place',
            newFields: [
              TextFormField(
                key: const ValueKey('corr_place'),
                controller: _placeName,
                maxLength: 255,
                decoration: const InputDecoration(labelText: 'Place (city, town, site)'),
                validator: (v) => (v ?? '').trim().isEmpty ? 'Name the place' : null,
              ),
              TextFormField(
                key: const ValueKey('corr_country'),
                controller: _country,
                maxLength: 128,
                decoration: const InputDecoration(labelText: 'Country (today\'s name)'),
              ),
              TextFormField(
                controller: _area,
                maxLength: 255,
                decoration: const InputDecoration(labelText: 'Province or area (optional)'),
              ),
            ],
          ),
        ],
        if (_field == CorrectionField.person) ...[
          if (e.people.isNotEmpty)
            Text('On the event: ${e.people.map((p) => p.name).join(', ')}',
                style: const TextStyle(color: AppColors.onSurfaceMuted, fontSize: 12.5)),
          ..._picker<PersonHit>(
            prefix: 'person',
            hint: 'Find the person',
            query: _personQuery,
            hits: _personHits,
            picked: _personPick,
            suggesting: _personNew,
            id: (h) => h.id,
            title: (h) => h.name,
            subtitle: (h) => [
              if (h.description != null && h.description!.isNotEmpty) h.description!,
              h.events == 1 ? '1 event' : '${h.events} events',
            ].join(' · '),
            onPick: (h) => setState(() {
              _personPick = h;
              _pickError = null;
            }),
            onSuggest: (on) => setState(() {
              _personNew = on;
              _pickError = null;
              if (on && _personName.text.isEmpty) _personName.text = _personQuery.text.trim();
            }),
            newLabel: 'Not in the list? Suggest someone new',
            newFields: [
              TextFormField(
                key: const ValueKey('corr_person'),
                controller: _personName,
                maxLength: 255,
                decoration: const InputDecoration(labelText: 'Name'),
                validator: (v) {
                  final t = (v ?? '').trim();
                  if (t.length < 2) return 'Write the name';
                  final k = t.toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
                  if (e.people.any((p) => p.name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ') == k)) {
                    return 'Already on this event';
                  }
                  return null;
                },
              ),
              TextFormField(
                key: const ValueKey('corr_person_desc'),
                controller: _personDesc,
                maxLength: 500,
                decoration: const InputDecoration(labelText: 'Who they were (optional), e.g. "Fatimid general"'),
              ),
            ],
          ),
        ],
        _SourceFields(
            title: _srcTitle,
            url: _srcUrl,
            required: _field == CorrectionField.title || _field == CorrectionField.date),
        TextFormField(
          key: const ValueKey('corr_note'),
          controller: _note,
          maxLength: 500,
          decoration: const InputDecoration(labelText: 'Note (optional)'),
        ),
        const SizedBox(height: 8),
        FilledButton(
          key: const ValueKey('corr_save'),
          onPressed: () {
            final ok = _form.currentState!.validate();
            if (!_picked) {
              setState(() => _pickError = _field == CorrectionField.person
                  ? 'Pick someone from the search, or suggest someone new'
                  : 'Pick a place from the search, or suggest a new one');
              return;
            }
            if (!ok) return;
            final src = _source(_srcTitle, _srcUrl);
            final replaces = widget.editing?['id'];
            Navigator.pop(context, {
              'field': _field.wire,
              if (_field == CorrectionField.person && replaces is num) 'replaces': replaces.toInt(),
              ..._value(),
              if (src != null) 'source': src,
              if (_trimOrNull(_note.text) != null) 'note': _note.text.trim(),
            });
          },
          child: Text(switch (_field) {
            _ when widget.editing != null => 'Save changes',
            CorrectionField.place when _addingPlace => 'Add place',
            CorrectionField.person => 'Add person',
            _ => 'Send correction',
          }),
        ),
      ]),
    );
  }

  List<Widget> _dateFields() => [
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'western', label: Text('Gregorian')),
            ButtonSegment(value: 'hijri', label: Text('Hijri')),
          ],
          selected: {_calendar},
          onSelectionChanged: (s) => setState(() {
            _calendar = s.first;
            _bce = false;
          }),
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<DatePrecision>(
          initialValue: _precision,
          decoration: const InputDecoration(labelText: 'How exact'),
          items: const [
            DropdownMenuItem(value: DatePrecision.day, child: Text('Exact day')),
            DropdownMenuItem(value: DatePrecision.month, child: Text('Month')),
            DropdownMenuItem(value: DatePrecision.year, child: Text('Year')),
            DropdownMenuItem(value: DatePrecision.approximate, child: Text('Around that year')),
          ],
          onChanged: (v) => setState(() => _precision = v ?? DatePrecision.day),
        ),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (_precision == DatePrecision.day)
            SizedBox(
              width: 70,
              child: TextFormField(
                key: const ValueKey('alt_day'),
                controller: _day,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Day'),
                validator: (v) {
                  final d = int.tryParse(v ?? '');
                  return d == null || d < 1 || d > (_hijri ? 30 : 31) ? 'Day?' : null;
                },
              ),
            ),
          if (_needsMonth) ...[
            const SizedBox(width: 8),
            Expanded(
              child: DropdownButtonFormField<int>(
                initialValue: _month,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Month'),
                items: [
                  for (var i = 0; i < 12; i++)
                    DropdownMenuItem(value: i + 1, child: Text(_months[i], overflow: TextOverflow.ellipsis)),
                ],
                onChanged: (v) => setState(() => _month = v ?? 1),
              ),
            ),
          ],
          const SizedBox(width: 8),
          SizedBox(
            width: 90,
            child: TextFormField(
              key: const ValueKey('alt_year'),
              controller: _year,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: _hijri ? 'Year AH' : 'Year'),
              validator: (v) {
                final y = int.tryParse(v ?? '');
                return y == null || y < 1 || y > 9999 ? 'Year?' : null;
              },
            ),
          ),
        ]),
        if (!_hijri)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            value: _bce,
            title: const Text('Before the Common Era (BCE)'),
            onChanged: (v) => setState(() => _bce = v ?? false),
          ),
      ];
}

/// One correction proposal as a line: "Title: …", "Date: 7 Ramadan 362 AH",
/// "Place: Cairo · Egypt".
String describeCorrection(String? field, Map<String, dynamic> value) {
  switch (CorrectionField.parse(field)) {
    case CorrectionField.title:
      return 'Title: ${value['title'] ?? ''}';
    case CorrectionField.date:
      final d = value['date'];
      return 'Date: ${d is Map ? formatEngageDate(d.cast()) : '?'}';
    case CorrectionField.place:
      final parts = [value['name'], value['area'], value['country']].whereType<String>().where((s) => s.isNotEmpty);
      return 'Place: ${parts.join(' · ')}${value['place_id'] == null ? ' (new)' : ''}';
    case CorrectionField.person:
      final d = value['description'] as String?;
      return 'Add ${value['name'] ?? '?'}${value['person_id'] == null ? ' (new)' : ''}'
          '${d == null || d.isEmpty ? '' : ' · $d'}';
    case null:
      return '';
  }
}

/// "Part of the same story": link this event to others. Find them by
/// words, among the events of the day (or year) before, the same one or the
/// one after, or by stepping on through the same book. Pick as many as you
/// like across the tabs; the sheet returns `{targets: [ids], note?}`.
/// [linked] are the events already linked from this one (shown ticked, not
/// sent again); at most [room] more can be picked.
Future<Map<String, Object?>?> showLinkSheet(BuildContext context,
    {required HistEvent event, Set<int> linked = const {}, int room = kLinksPerEventMax}) {
  return _sheet(context, _LinkForm(event: event, linked: linked, room: room));
}

enum _LinkSource { search, before, same, after, book }

class _LinkForm extends StatefulWidget {
  const _LinkForm({required this.event, required this.linked, required this.room});
  final HistEvent event;
  final Set<int> linked;
  final int room;

  @override
  State<_LinkForm> createState() => _LinkFormState();
}

class _LinkFormState extends State<_LinkForm> {
  final _q = TextEditingController();
  final _note = TextEditingController();
  _LinkSource _tab = _LinkSource.search;
  SearchResults? _results;

  /// Picked events by id (title and year, for the list of picks).
  final _picked = <int, String>{};

  // Day before / same / after, loaded once each.
  final _nearby = <_LinkSource, List<ThreadItem>>{};
  final _nearbyFailed = <_LinkSource>{};

  // The books this event comes from, and the part of the chosen one shown.
  List<ThreadSummary>? _books;
  bool _booksFailed = false;
  ThreadSummary? _book;
  FullThread? _bookThread;
  int _from = 0, _to = 0; // the shown slice of _bookThread.events
  static const _bookPage = 20;

  bool get _byDay => widget.event.date.precision == DatePrecision.day;

  @override
  void initState() {
    super.initState();
    unawaited(_loadBooks());
  }

  Future<void> _loadBooks() async {
    try {
      final t = await ChronologyService.instance.threadsOf(widget.event.id, perSide: 0);
      if (!mounted) return;
      setState(() => _books = [for (final x in t) if (x.kind == ThreadKind.source) x]);
    } catch (_) {
      if (mounted) setState(() => _booksFailed = true);
    }
  }

  Future<void> _search() async {
    final t = _q.text.trim();
    if (t.isEmpty) return;
    final r = SearchResults(SearchQuery(text: t, fatimidOnly: widget.event.section == 'fatimid'));
    setState(() => _results = r);
    await r.start();
    if (mounted) setState(() {});
  }

  Future<void> _loadNearby(_LinkSource s) async {
    if (_nearby.containsKey(s)) return;
    _nearbyFailed.remove(s);
    final step = switch (s) { _LinkSource.before => -1, _LinkSource.after => 1, _ => 0 };
    try {
      final n = await ChronologyService.instance.nearby(widget.event.id, step);
      if (mounted) setState(() => _nearby[s] = n.events);
    } catch (_) {
      if (mounted) setState(() => _nearbyFailed.add(s));
    }
  }

  Future<void> _openBook(ThreadSummary b) async {
    setState(() {
      _book = b;
      _bookThread = null;
    });
    try {
      final t = await ChronologyService.instance.thread(ThreadKind.source, b.id, around: widget.event.id);
      if (!mounted || _book?.id != b.id) return;
      final at = t.events.indexWhere((e) => e.id == widget.event.id);
      final here = at < 0 ? 0 : at;
      setState(() {
        _bookThread = t;
        // Start on this event and what comes next in the book.
        _from = here;
        _to = (here + 1 + _bookPage).clamp(0, t.events.length);
      });
    } catch (_) {
      if (mounted) setState(() => _booksFailed = true);
    }
  }

  void _select(_LinkSource s) {
    setState(() => _tab = s);
    if (s == _LinkSource.before || s == _LinkSource.same || s == _LinkSource.after) unawaited(_loadNearby(s));
    if (s == _LinkSource.book && _book == null && (_books?.length ?? 0) == 1) unawaited(_openBook(_books!.first));
  }

  String _label(_LinkSource s) => switch (s) {
        _LinkSource.search => 'Search',
        _LinkSource.before => _byDay ? 'Day before' : 'Year before',
        _LinkSource.same => _byDay ? 'Same day' : 'Same year',
        _LinkSource.after => _byDay ? 'Day after' : 'Year after',
        _LinkSource.book => 'Same book',
      };

  bool get _full => _picked.length >= widget.room;

  void _toggle(int id, String label) {
    setState(() {
      if (_picked.remove(id) == null && !_full) _picked[id] = label;
    });
  }

  Widget _row(int id, String title, String meta) {
    final here = id == widget.event.id;
    final done = widget.linked.contains(id);
    final on = done || _picked.containsKey(id);
    return CheckboxListTile(
      key: ValueKey('link_pick_$id'),
      contentPadding: EdgeInsets.zero,
      dense: true,
      controlAffinity: ListTileControlAffinity.leading,
      value: here ? null : on,
      tristate: here,
      activeColor: AppColors.accent,
      onChanged: here || done || (!on && _full) ? null : (_) => _toggle(id, title),
      title: Text(title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: here ? const TextStyle(fontWeight: FontWeight.w700) : null),
      subtitle: Text([if (here) 'This event', if (done) 'linked already', if (meta.isNotEmpty) meta].join(' · ')),
    );
  }

  Widget _muted(String t) => Padding(
        padding: const EdgeInsets.all(8),
        child: Text(t, style: const TextStyle(color: AppColors.onSurfaceMuted)),
      );

  Widget _itemRow(ThreadItem e) => _row(e.id, e.title, e.yearLabel);

  List<Widget> _searchTab() {
    final r = _results;
    final found = r == null ? const <HistEvent>[] : [for (final e in r.events) if (e.id != widget.event.id) e];
    return [
      Row(children: [
        Expanded(
          child: TextField(
            key: const ValueKey('link_query'),
            controller: _q,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _search(),
            decoration: const InputDecoration(labelText: 'Find the other event (words of its title)'),
          ),
        ),
        IconButton(key: const ValueKey('link_search'), onPressed: _search, icon: const Icon(Icons.search)),
      ]),
      if (r != null && r.loading) const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator())),
      if (r != null && r.error != null) _muted('Search needs a connection.'),
      if (r != null && !r.loading && r.error == null && found.isEmpty) _muted('No event matches.'),
      for (final e in found.take(30))
        _row(e.id, e.title, [e.date.yearLabel, e.place?.label].whereType<String>().join(' · ')),
    ];
  }

  List<Widget> _nearbyTab(_LinkSource s) {
    final list = _nearby[s];
    if (_nearbyFailed.contains(s)) return [_muted('This needs a connection.')];
    if (list == null) return const [Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator()))];
    if (list.isEmpty) return [_muted('No other events then.')];
    return [for (final e in list) _itemRow(e)];
  }

  List<Widget> _bookTab() {
    final books = _books;
    if (_booksFailed) return [_muted('This needs a connection.')];
    if (books == null) return const [Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator()))];
    if (books.isEmpty) return [_muted('No other event comes from the same book as this one.')];
    final t = _bookThread;
    return [
      if (books.length > 1)
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final b in books)
            ChoiceChip(
              key: ValueKey('link_book_${b.id}'),
              label: Text(b.title, overflow: TextOverflow.ellipsis),
              selected: _book?.id == b.id,
              onSelected: (_) => _openBook(b),
            ),
        ]),
      if (_book != null && t == null)
        const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator())),
      if (t != null) ...[
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text('${t.title} · ${t.total} events',
              style: const TextStyle(fontSize: 12, color: AppColors.onSurfaceMuted)),
        ),
        if (_from > 0)
          TextButton.icon(
            key: const ValueKey('link_book_earlier'),
            onPressed: () => setState(() => _from = (_from - _bookPage).clamp(0, _from)),
            icon: const Icon(Icons.expand_less),
            label: const Text('Earlier in the book'),
          ),
        for (final e in t.events.sublist(_from, _to)) _itemRow(e),
        if (_to < t.events.length)
          TextButton.icon(
            key: const ValueKey('link_book_later'),
            onPressed: () => setState(() => _to = (_to + _bookPage).clamp(0, t.events.length)),
            icon: const Icon(Icons.expand_more),
            label: const Text('Next in the book'),
          ),
        if (_to < t.events.length)
          TextButton(
            key: const ValueKey('link_book_take_next'),
            onPressed: _full
                ? null
                : () => setState(() {
                      // Tick every event shown after this one that isn't yet.
                      final here = t.events.indexWhere((e) => e.id == widget.event.id);
                      for (final e in t.events.sublist((here + 1).clamp(_from, _to), _to)) {
                        if (_full) break;
                        if (!widget.linked.contains(e.id)) _picked.putIfAbsent(e.id, () => e.title);
                      }
                    }),
            child: const Text('Pick all shown after this one'),
          ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const _SheetTitle('Part of the same story',
          'Link events that belong to this one\'s story (what led to it, what came of it). '
              'Linked events show in each other\'s chronology once enough readers agree.'),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          for (final s in _LinkSource.values)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                key: ValueKey('link_tab_${s.name}'),
                label: Text(_label(s)),
                selected: _tab == s,
                onSelected: (_) => _select(s),
              ),
            ),
        ]),
      ),
      const SizedBox(height: 6),
      ...switch (_tab) {
        _LinkSource.search => _searchTab(),
        _LinkSource.book => _bookTab(),
        final s => _nearbyTab(s),
      },
      if (_picked.isNotEmpty) ...[
        const SizedBox(height: 8),
        Text(_full ? '${_picked.length} picked (the most for this event)' : '${_picked.length} picked',
            key: const ValueKey('link_count'), style: const TextStyle(fontWeight: FontWeight.w600)),
        Wrap(spacing: 6, runSpacing: 4, children: [
          for (final e in _picked.entries)
            InputChip(
              key: ValueKey('link_picked_${e.key}'),
              label: Text(e.value, overflow: TextOverflow.ellipsis),
              deleteIcon: Icon(Icons.close, key: ValueKey('link_unpick_${e.key}'), size: 16),
              onDeleted: () => setState(() => _picked.remove(e.key)),
            ),
        ]),
        TextField(
          controller: _note,
          maxLength: 500,
          decoration: const InputDecoration(labelText: 'How are they linked? (optional)'),
        ),
      ],
      const SizedBox(height: 8),
      FilledButton(
        key: const ValueKey('link_save'),
        onPressed: _picked.isEmpty
            ? null
            : () => Navigator.pop(context, {
                  'targets': _picked.keys.toList(),
                  if (_trimOrNull(_note.text) != null) 'note': _note.text.trim(),
                }),
        child: Text(_picked.length > 1 ? 'Link ${_picked.length} events' : 'Link events'),
      ),
    ]);
  }
}

/// Languages offered for translation. Codes are what the server stores.
const kTranslationLanguages = <String, String>{
  'lsd': 'Lisaan ud Dawat',
  'ur': 'Urdu',
  'ar': 'Arabic',
  'gu': 'Gujarati',
  'hi': 'Hindi',
  'fa': 'Persian',
  'tr': 'Turkish',
  'id': 'Indonesian',
  'ms': 'Malay',
  'sw': 'Swahili',
  'fr': 'French',
  'es': 'Spanish',
  'de': 'German',
};

const _rtl = {'lsd', 'ur', 'ar', 'fa'};

/// Right-to-left for Lisaan ud Dawat, Urdu, Arabic and Persian.
TextDirection textDirectionFor(String? lang) => _rtl.contains(lang) ? TextDirection.rtl : TextDirection.ltr;

/// The event's title and summary in another language.
Future<Map<String, Object?>?> showTranslateSheet(BuildContext context,
    {required String title, required String summary, String? lang, String? existingTitle, String? existingSummary}) {
  return _sheet(
      context,
      _TranslateForm(
          sourceTitle: title,
          sourceSummary: summary,
          lang: lang,
          existingTitle: existingTitle,
          existingSummary: existingSummary));
}

class _TranslateForm extends StatefulWidget {
  const _TranslateForm(
      {required this.sourceTitle, required this.sourceSummary, this.lang, this.existingTitle, this.existingSummary});
  final String sourceTitle;
  final String sourceSummary;
  final String? lang;
  final String? existingTitle;
  final String? existingSummary;

  @override
  State<_TranslateForm> createState() => _TranslateFormState();
}

class _TranslateFormState extends State<_TranslateForm> {
  final _form = GlobalKey<FormState>();
  late String _lang = widget.lang ?? 'ur';
  late final _title = TextEditingController(text: widget.existingTitle ?? '');
  late final _summary = TextEditingController(text: widget.existingSummary ?? '');

  @override
  Widget build(BuildContext context) {
    final dir = _rtl.contains(_lang) ? TextDirection.rtl : TextDirection.ltr;
    return Form(
      key: _form,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const _SheetTitle('Translate', 'The best translation in each language becomes the one readers see.'),
        DropdownButtonFormField<String>(
          initialValue: _lang,
          decoration: const InputDecoration(labelText: 'Language'),
          items: [
            for (final e in kTranslationLanguages.entries)
              DropdownMenuItem(value: e.key, child: Text(e.value)),
          ],
          onChanged: (v) => setState(() => _lang = v ?? _lang),
        ),
        const SizedBox(height: 8),
        Text(widget.sourceTitle, style: const TextStyle(color: AppColors.onSurfaceMuted)),
        TextFormField(
          key: const ValueKey('tr_title'),
          controller: _title,
          maxLength: 300,
          textDirection: dir,
          decoration: const InputDecoration(labelText: 'Title'),
          validator: (v) => v == null || v.trim().isEmpty ? 'Translate the title' : null,
        ),
        if (widget.sourceSummary.isNotEmpty && widget.sourceSummary != widget.sourceTitle)
          TextFormField(
            key: const ValueKey('tr_summary'),
            controller: _summary,
            maxLength: 2000,
            maxLines: 4,
            minLines: 2,
            textDirection: dir,
            decoration: const InputDecoration(labelText: 'Summary (optional)'),
          ),
        const SizedBox(height: 8),
        FilledButton(
          key: const ValueKey('tr_save'),
          onPressed: () {
            if (!_form.currentState!.validate()) return;
            Navigator.pop(context, {
              'lang': _lang,
              'title': _title.text.trim(),
              if (_trimOrNull(_summary.text) != null) 'summary': _summary.text.trim(),
            });
          },
          child: const Text('Save translation'),
        ),
      ]),
    );
  }
}

/// "I was there", with an optional short testimony (+5 points).
Future<Map<String, Object?>?> showWitnessSheet(BuildContext context, {String? existing}) {
  final text = TextEditingController(text: existing ?? '');
  return _sheet(
    context,
    Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const _SheetTitle('I was there',
          'Say where you were or what you saw. Testimonies are public and moderated.'),
      TextField(
        key: const ValueKey('testimony'),
        controller: text,
        maxLength: 1000,
        maxLines: 5,
        minLines: 3,
        decoration: const InputDecoration(labelText: 'Testimony (optional)'),
      ),
      const SizedBox(height: 8),
      FilledButton(
        key: const ValueKey('witness_save'),
        onPressed: () => Navigator.pop(context, {
          if (_trimOrNull(text.text) != null) 'testimony': text.text.trim(),
        }),
        child: const Text('I was there'),
      ),
    ]),
  );
}
