import 'package:flutter/material.dart';

import 'package:jadavil/calendar/date_format.dart';
import 'package:jadavil/data/point_rules.dart';
import 'package:jadavil/pages/event_detail.dart';
import 'package:jadavil/pages/sign_in.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/ids.dart';
import 'package:jadavil/services/submission_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/linen_background.dart';

/// Propose an event, and follow what happened to earlier ones. An admin
/// reviews every submission (seed queue); publishing it pays the bonus.
class SubmitEventPage extends StatefulWidget {
  const SubmitEventPage({super.key});

  @override
  State<SubmitEventPage> createState() => _SubmitEventPageState();
}

class _SubmitEventPageState extends State<SubmitEventPage> {
  final _form = GlobalKey<FormState>();
  final _title = TextEditingController();
  final _summary = TextEditingController();
  final _year = TextEditingController();
  final _day = TextEditingController();
  final _place = TextEditingController();
  final _country = TextEditingController();
  final _people = TextEditingController();
  final _sourceTitle = TextEditingController();
  final _sourceUrl = TextEditingController();
  String _category = 'event';
  bool _hijri = false;
  bool _bce = false;
  bool _approximate = false;
  int _month = 1;
  bool _busy = false;

  /// Kept across retries of the same form, so a resend is not a duplicate.
  String _clientId = newClientId();
  List<Submission>? _mine;

  @override
  void initState() {
    super.initState();
    _loadMine();
  }

  @override
  void dispose() {
    for (final c in [_title, _summary, _year, _day, _place, _country, _people, _sourceTitle, _sourceUrl]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _loadMine() async {
    if (!AuthService.instance.signedIn) return;
    try {
      final m = await SubmissionService.instance.mine();
      if (mounted) setState(() => _mine = m);
    } catch (_) {}
  }

  void _snack(String m) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(m)));

  static const _errors = {
    'date_invalid': 'That date does not exist in the calendar you chose.',
    'date_future': 'Events must already have happened.',
    'field:sources': 'Add at least one source.',
    'field:source.url': 'The source link must start with http:// or https://.',
  };

  Future<void> _submit() async {
    if (!AuthService.instance.signedIn) {
      await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SignInPage()));
      if (!AuthService.instance.signedIn || !mounted) return;
      await _loadMine();
    }
    if (!_form.currentState!.validate()) return;
    final y = int.parse(_year.text.trim());
    // Astronomical numbering for both calendars: 1 BCE / 1 BH is year 0.
    final year = _bce ? 1 - y : y;
    final people = _people.text.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    setState(() => _busy = true);
    try {
      final pts = await SubmissionService.instance.submit({
        'client_id': _clientId,
        'category': _category,
        'title': _title.text.trim(),
        'summary': _summary.text.trim(),
        'date': {
          'calendar': _hijri ? 'hijri' : 'western',
          'year': year,
          'month': _month,
          'day': int.parse(_day.text.trim()),
          'precision': _approximate ? 'approximate' : 'day',
        },
        'place': {
          'name': _place.text.trim(),
          if (_country.text.trim().isNotEmpty) 'country': _country.text.trim(),
        },
        'people': people,
        'sources': [
          {
            'title': _sourceTitle.text.trim(),
            if (_sourceUrl.text.trim().isNotEmpty) 'url': _sourceUrl.text.trim(),
          }
        ],
      });
      if (!mounted) return;
      _snack(pts > 0
          ? 'Sent for review · +$pts points. $kSubmitApprovalBonus more when it is published.'
          : 'Sent for review.');
      _form.currentState!.reset();
      for (final c in [_title, _summary, _year, _day, _place, _country, _people, _sourceTitle, _sourceUrl]) {
        c.clear();
      }
      setState(() {
        _clientId = newClientId();
        _approximate = false;
        _bce = false;
      });
      await _loadMine();
    } on ApiException catch (e) {
      if (mounted) _snack(_errors[e.error] ?? 'Not sent (${e.error})');
    } catch (_) {
      if (mounted) _snack('Could not reach Jadavil. Your text is kept: try again when you are online.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String? _required(String? v) => (v == null || v.trim().isEmpty) ? 'Required' : null;

  @override
  Widget build(BuildContext context) {
    final months = _hijri ? kHijriMonths : kWesternMonths;
    return Scaffold(
      appBar: AppBar(title: const Text('Submit an event')),
      body: LinenBackground(
        child: Form(
          key: _form,
          child: ListView(padding: const EdgeInsets.all(16), children: [
            const Text(
              'Know of an event that belongs in the tables? Tell us when and where it happened and '
              'where you read about it. An editor checks every submission before it is published.',
              style: TextStyle(height: 1.5),
            ),
            const SizedBox(height: 12),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'event', label: Text('Event')),
                ButtonSegment(value: 'birth', label: Text('Birth')),
                ButtonSegment(value: 'death', label: Text('Death')),
              ],
              selected: {_category},
              onSelectionChanged: (s) => setState(() => _category = s.first),
            ),
            const SizedBox(height: 12),
            TextFormField(
              key: const ValueKey('sub_title'),
              controller: _title,
              maxLength: 255,
              decoration: const InputDecoration(labelText: 'Title'),
              validator: _required,
            ),
            TextFormField(
              key: const ValueKey('sub_summary'),
              controller: _summary,
              maxLength: 2000,
              minLines: 2,
              maxLines: 6,
              decoration: const InputDecoration(labelText: 'What happened'),
              validator: _required,
            ),
            const SizedBox(height: 8),
            Row(children: [
              const Text('Date', style: TextStyle(fontWeight: FontWeight.w700)),
              const Spacer(),
              ChoiceChip(
                key: const ValueKey('sub_western'),
                label: const Text('Western'),
                selected: !_hijri,
                onSelected: (_) => setState(() => _hijri = false),
              ),
              const SizedBox(width: 6),
              ChoiceChip(
                key: const ValueKey('sub_hijri'),
                label: const Text('Hijri'),
                selected: _hijri,
                onSelected: (_) => setState(() => _hijri = true),
              ),
            ]),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(
                width: 70,
                child: TextFormField(
                  key: const ValueKey('sub_day'),
                  controller: _day,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Day'),
                  validator: (v) {
                    final d = int.tryParse(v?.trim() ?? '');
                    return d == null || d < 1 || d > 31 ? '1–31' : null;
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: DropdownButtonFormField<int>(
                  key: ValueKey('sub_month_$_hijri'),
                  initialValue: _month,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Month'),
                  items: [
                    for (var i = 0; i < 12; i++)
                      DropdownMenuItem(value: i + 1, child: Text(months[i], overflow: TextOverflow.ellipsis)),
                  ],
                  onChanged: (m) => setState(() => _month = m ?? 1),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 90,
                child: TextFormField(
                  key: const ValueKey('sub_year'),
                  controller: _year,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: _hijri ? 'Year AH' : 'Year'),
                  validator: (v) {
                    final y = int.tryParse(v?.trim() ?? '');
                    return y == null || y < 1 || y > 5000 ? 'A year' : null;
                  },
                ),
              ),
            ]),
            Wrap(spacing: 12, children: [
              FilterChip(
                label: Text(_hijri ? 'Before the Hijra (BH)' : 'BCE'),
                selected: _bce,
                onSelected: (v) => setState(() => _bce = v),
              ),
              FilterChip(
                key: const ValueKey('sub_approx'),
                label: const Text('Approximate date'),
                selected: _approximate,
                onSelected: (v) => setState(() => _approximate = v),
              ),
            ]),
            const SizedBox(height: 8),
            TextFormField(
              key: const ValueKey('sub_place'),
              controller: _place,
              decoration: const InputDecoration(labelText: 'Where (city, site or region)'),
              validator: _required,
            ),
            TextFormField(
              key: const ValueKey('sub_country'),
              controller: _country,
              decoration: const InputDecoration(labelText: 'Country (today\'s name)'),
            ),
            TextFormField(
              key: const ValueKey('sub_people'),
              controller: _people,
              decoration: const InputDecoration(
                  labelText: 'Main people (optional)', helperText: 'Separate names with commas'),
            ),
            const SizedBox(height: 8),
            const Text('Source', style: TextStyle(fontWeight: FontWeight.w700)),
            TextFormField(
              key: const ValueKey('sub_source'),
              controller: _sourceTitle,
              decoration: const InputDecoration(labelText: 'Book, article or record'),
              validator: _required,
            ),
            TextFormField(
              key: const ValueKey('sub_source_url'),
              controller: _sourceUrl,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(labelText: 'Link (optional)'),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              key: const ValueKey('sub_send'),
              onPressed: _busy ? null : _submit,
              icon: const Icon(Icons.send),
              label: Text('Send for review · +$kSubmitPoints points'),
            ),
            if (_mine != null && _mine!.isNotEmpty) ...[
              const SizedBox(height: 28),
              const Text('YOUR SUBMISSIONS',
                  style: TextStyle(fontSize: 12, letterSpacing: 1.2, fontWeight: FontWeight.w700, color: AppColors.accent)),
              for (final s in _mine!) _SubmissionTile(s),
            ],
          ]),
        ),
      ),
    );
  }
}

class _SubmissionTile extends StatelessWidget {
  const _SubmissionTile(this.s);
  final Submission s;

  @override
  Widget build(BuildContext context) {
    final (label, bg, fg) = switch (s.state) {
      'published' => ('Published', AppColors.verifiedBg, AppColors.verifiedFg),
      'rejected' => ('Not accepted', AppColors.disputedBg, AppColors.disputedFg),
      'removed' => ('Withdrawn', AppColors.pendingBg, AppColors.pendingFg),
      _ => ('Waiting for review', AppColors.pendingBg, AppColors.pendingFg),
    };
    final when = [
      if (s.day != null && s.month != null) '${s.day} ${kWesternMonths[s.month! - 1]}',
      if (s.year != null) s.year! < 0 ? '${-s.year!} BCE' : '${s.year}',
    ].join(' ');
    return ListTile(
      key: ValueKey('submission_${s.id}'),
      contentPadding: EdgeInsets.zero,
      title: Text(s.title),
      subtitle: Text([when, if (s.place != null) s.place!, if (s.note != null) 'Editor: ${s.note}'].join(' · ')),
      trailing: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(10)),
        child: Text(label, style: TextStyle(color: fg, fontSize: 12)),
      ),
      onTap: s.eventId == null
          ? null
          : () async {
              final e = await SyncService.instance.loadEvent(s.eventId!);
              if (e == null || !context.mounted) return;
              await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => EventDetailPage(event: e)));
            },
    );
  }
}
