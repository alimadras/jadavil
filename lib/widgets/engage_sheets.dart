import 'package:flutter/material.dart';

import 'package:jadavil/calendar/date_format.dart';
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

/// Source title + optional link, shared by verdict and alternate date.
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

/// True / not true, with an optional source (+3 points).
Future<Map<String, Object?>?> showVerdictSheet(BuildContext context, {required bool value}) {
  final title = TextEditingController(), url = TextEditingController();
  final form = GlobalKey<FormState>();
  return _sheet(
    context,
    Form(
      key: form,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _SheetTitle(value ? 'This is true' : 'This is not right',
            'Naming a source makes your verdict count for more.'),
        _SourceFields(title: title, url: url, required: false),
        const SizedBox(height: 8),
        FilledButton(
          key: const ValueKey('verdict_save'),
          onPressed: () {
            if (!form.currentState!.validate()) return;
            final src = _source(title, url);
            Navigator.pop(context, {'value': value, if (src != null) 'source': src});
          },
          child: const Text('Save verdict'),
        ),
      ]),
    ),
  );
}

/// Another date for the event, from a source (required).
Future<Map<String, Object?>?> showAltDateSheet(BuildContext context, {int? defaultYear}) {
  return _sheet(context, _AltDateForm(defaultYear: defaultYear));
}

class _AltDateForm extends StatefulWidget {
  const _AltDateForm({this.defaultYear});
  final int? defaultYear;

  @override
  State<_AltDateForm> createState() => _AltDateFormState();
}

class _AltDateFormState extends State<_AltDateForm> {
  final _form = GlobalKey<FormState>();
  String _calendar = 'western';
  DatePrecision _precision = DatePrecision.day;
  bool _bce = false;
  late final _year = TextEditingController(text: widget.defaultYear?.abs().toString() ?? '');
  int _month = 1;
  final _day = TextEditingController();
  final _srcTitle = TextEditingController(), _srcUrl = TextEditingController();
  final _note = TextEditingController();

  bool get _hijri => _calendar == 'hijri';
  bool get _needsMonth => _precision == DatePrecision.day || _precision == DatePrecision.month;

  List<String> get _months => _hijri ? kHijriMonths : kWesternMonths;

  @override
  Widget build(BuildContext context) {
    return Form(
      key: _form,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const _SheetTitle('Another date',
            'If a source puts this on a different date, add it with the source.'),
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
        _SourceFields(title: _srcTitle, url: _srcUrl, required: true),
        TextFormField(
          controller: _note,
          maxLength: 500,
          decoration: const InputDecoration(labelText: 'Note (optional)'),
        ),
        const SizedBox(height: 8),
        FilledButton(
          key: const ValueKey('alt_save'),
          onPressed: () {
            if (!_form.currentState!.validate()) return;
            final y = int.parse(_year.text.trim());
            // Astronomical years: 1 BCE is 0 (the server's convention).
            final year = _bce ? 1 - y : y;
            Navigator.pop(context, {
              'date': {
                'calendar': _calendar,
                'year': year,
                if (_needsMonth) 'month': _month,
                if (_precision == DatePrecision.day) 'day': int.parse(_day.text.trim()),
                'precision': _precision.name,
              },
              'source': _source(_srcTitle, _srcUrl),
              if (_trimOrNull(_note.text) != null) 'note': _note.text.trim(),
            });
          },
          child: const Text('Add date'),
        ),
      ]),
    );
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
