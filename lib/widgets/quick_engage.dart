import 'dart:async';

import 'package:flutter/material.dart';

import 'package:jadavil/data/point_rules.dart';
import 'package:jadavil/models/event.dart';
import 'package:jadavil/pages/sign_in.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/engagement_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/engage_sheets.dart';

/// Relevance score a home-screen mark stands for (the detail page keeps
/// the 1-5 stars for nuance).
const kRelevantScore = 5;
const kNotRelevantScore = 1;

/// Whether a stored relevance score reads as "interesting".
bool isRelevantScore(int s) => s >= 4;

/// The home screen's call to action under each card: the main choice
/// (interesting / not interesting) and quick icons for translate, I was there,
/// correct (title, date or place) and, when the event has no place yet, add
/// the place. Comments, sources and the rest stay on the event page. [onMarked] runs after a relevance mark, so the deck can move
/// on to the next card.
class QuickEngage extends StatefulWidget {
  const QuickEngage({super.key, required this.event, this.onMarked});

  final HistEvent event;
  final void Function(int score)? onMarked;

  @override
  State<QuickEngage> createState() => _QuickEngageState();
}

class _QuickEngageState extends State<QuickEngage> {
  Map<String, Map<String, dynamic>> _mine = const {};
  bool _busy = false;

  int get _id => widget.event.id;

  @override
  void initState() {
    super.initState();
    DBHelper.instance.changes.addListener(_read);
    unawaited(_read());
  }

  @override
  void didUpdateWidget(QuickEngage old) {
    super.didUpdateWidget(old);
    if (old.event.id != widget.event.id) unawaited(_read());
  }

  @override
  void dispose() {
    DBHelper.instance.changes.removeListener(_read);
    super.dispose();
  }

  Future<void> _read() async {
    final m = await DBHelper.instance.mine(_id);
    if (mounted) setState(() => _mine = m);
  }

  Map<String, dynamic>? _one(EngageKind k) => _mine[EngagementService.okey(_id, k)];
  bool _any(EngageKind k) => _mine.keys.any((key) => key.startsWith('$_id:${k.wire}:'));

  Future<bool> _signedIn() async {
    if (AuthService.instance.signedIn) return true;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SignInPage()));
    return AuthService.instance.signedIn;
  }

  void _snack(String m) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(m), duration: const Duration(seconds: 2)));

  static const _errors = {
    'same_value': 'That is what the event says already.',
    'not_dated': 'This day comes back every year: it has no date to correct.',
    'not_recent': '"I was there" is only for events of the last $kWitnessYears years.',
    'not_found': 'This event is no longer available.',
  };

  Future<bool> _submit(EngageKind kind, Map<String, Object?> fields, String label, {bool quiet = false}) async {
    if (_busy) return false;
    setState(() => _busy = true);
    try {
      final r = await EngagementService.instance.submit(_id, kind, fields);
      if (!mounted) return false;
      if (r.error != null) {
        _snack(_errors[r.error] ?? 'Not saved (${r.error})');
        return false;
      }
      if (!quiet || r.estimatedPoints > 0) {
        _snack(!r.sent
            ? '$label · will send when you are online'
            : r.estimatedPoints > 0
                ? '$label · +${r.estimatedPoints} point${r.estimatedPoints == 1 ? '' : 's'}'
                : label);
      }
      return true;
    } catch (e) {
      if (mounted) _snack('Not saved: $e');
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _mark(int score) async {
    if (!await _signedIn() || !mounted) return;
    final ok = await _submit(EngageKind.relevance, {'score': score},
        isRelevantScore(score) ? 'Marked interesting' : 'Marked not interesting', quiet: true);
    if (ok) widget.onMarked?.call(score);
  }

  Future<void> _translate() async {
    if (!await _signedIn() || !mounted) return;
    final e = widget.event;
    final f = await showTranslateSheet(context, title: e.title, summary: e.summary);
    if (f != null) await _submit(EngageKind.translation, f, 'Translation saved');
  }

  Future<void> _witness() async {
    if (!await _signedIn() || !mounted) return;
    final f = await showWitnessSheet(context, existing: _one(EngageKind.witness)?['testimony'] as String?);
    if (f != null) await _submit(EngageKind.witness, f, 'Thank you for your testimony');
  }

  Future<void> _correct({CorrectionField? field}) async {
    if (!await _signedIn() || !mounted) return;
    final f = await showCorrectionSheet(context, event: widget.event, field: field);
    if (f != null) {
      await _submit(EngageKind.correction, f,
          f['field'] == 'place' && widget.event.place == null ? 'Place sent' : 'Correction sent');
    }
  }

  @override
  Widget build(BuildContext context) {
    final score = (_one(EngageKind.relevance)?['score'] as num?)?.toInt();
    final relevant = score != null && isRelevantScore(score);
    final notRelevant = score != null && score <= 2;
    final needsPlace = widget.event.place == null && widget.event.category != EventCategory.observance;
    final witnessOk = EngagementService.witnessAllowed(widget.event);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          Expanded(
            child: OutlinedButton.icon(
              key: ValueKey('mark_not_${widget.event.id}'),
              onPressed: _busy ? null : () => _mark(kNotRelevantScore),
              style: OutlinedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                backgroundColor: notRelevant ? AppColors.primary.withValues(alpha: 0.08) : null,
                textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
              icon: Icon(notRelevant ? Icons.thumb_down : Icons.thumb_down_outlined, size: 18),
              label: const Text('Not interesting', maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 2,
            child: FilledButton.icon(
              key: ValueKey('mark_relevant_${widget.event.id}'),
              onPressed: _busy ? null : () => _mark(kRelevantScore),
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                backgroundColor: relevant ? AppColors.verifiedFg : null,
                textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
              ),
              icon: Icon(relevant ? Icons.check_circle : Icons.thumb_up_alt_outlined, size: 18),
              label: const Text('Interesting', maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ),
        ]),
        const SizedBox(height: 6),
        Row(
          children: [
            _QuickIcon(
              key: ValueKey('quick_translate_${widget.event.id}'),
              icon: Icons.translate,
              label: 'Translate',
              done: _any(EngageKind.translation),
              onTap: _busy ? null : _translate,
            ),
            if (witnessOk)
              _QuickIcon(
                key: ValueKey('quick_witness_${widget.event.id}'),
                icon: Icons.front_hand_outlined,
                label: 'I was there',
                done: _one(EngageKind.witness) != null,
                onTap: _busy ? null : _witness,
              ),
            if (needsPlace)
              _QuickIcon(
                key: ValueKey('quick_add_place_${widget.event.id}'),
                icon: Icons.add_location_alt_outlined,
                label: 'Add place',
                done: _mine.containsKey(EngagementService.okey(_id, EngageKind.correction, field: 'place')),
                onTap: _busy ? null : () => _correct(field: CorrectionField.place),
              ),
            _QuickIcon(
              key: ValueKey('quick_correct_${widget.event.id}'),
              icon: Icons.edit_note,
              label: 'Correct',
              done: _any(EngageKind.correction),
              onTap: _busy ? null : _correct,
            ),
          ],
        ),
      ],
    );
  }
}

class _QuickIcon extends StatelessWidget {
  const _QuickIcon({super.key, required this.icon, required this.label, required this.done, required this.onTap});
  final IconData icon;
  final String label;
  final bool done;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = done ? AppColors.accent : AppColors.primary;
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(done ? Icons.check_circle : icon, size: 20, color: c),
            const SizedBox(height: 2),
            Text(label,
                maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11, color: c)),
          ]),
        ),
      ),
    );
  }
}
