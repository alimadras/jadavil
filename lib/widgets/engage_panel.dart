import 'dart:async';

import 'package:flutter/material.dart';

import 'package:jadavil/data/point_rules.dart';
import 'package:jadavil/models/event.dart';
import 'package:jadavil/pages/sign_in.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/engagement_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/engage_sheets.dart';

/// The engagement block of the event page: community counters, the
/// reader's relevance mark, verdict, other date, translation, "I was
/// there", and the discussion (comments + testimonies).
///
/// Reading is open to everyone; any action asks a signed-out reader to sign
/// in first. Actions are local-first ([EngagementService]).
class EngagePanel extends StatefulWidget {
  const EngagePanel({super.key, required this.event});

  final HistEvent event;

  @override
  State<EngagePanel> createState() => _EngagePanelState();
}

class _EngagePanelState extends State<EngagePanel> {
  Map<String, Map<String, dynamic>> _mine = const {};
  List<Map<String, dynamic>> _discussion = [];
  bool _more = false;
  bool _discussionLoaded = false;
  bool _discussionFailed = false;
  bool _busy = false;
  final _comment = TextEditingController();

  int get _id => widget.event.id;

  @override
  void initState() {
    super.initState();
    DBHelper.instance.changes.addListener(_onDbChange);
    AuthService.instance.addListener(_onAuth);
    unawaited(_loadMine());
    unawaited(_loadDiscussion());
  }

  @override
  void dispose() {
    DBHelper.instance.changes.removeListener(_onDbChange);
    AuthService.instance.removeListener(_onAuth);
    _comment.dispose();
    super.dispose();
  }

  void _onDbChange() => unawaited(_readMine());
  late bool _wasSignedIn = AuthService.instance.signedIn;

  /// Reload only on sign-in / sign-out, not on every points update.
  void _onAuth() {
    final now = AuthService.instance.signedIn;
    if (now == _wasSignedIn) return;
    _wasSignedIn = now;
    unawaited(_loadMine());
  }

  Future<void> _readMine() async {
    final m = await DBHelper.instance.mine(_id);
    if (mounted) setState(() => _mine = m);
  }

  Future<void> _loadMine() async {
    final m = await EngagementService.instance.loadMine(_id);
    if (mounted) setState(() => _mine = m);
  }

  Future<void> _loadDiscussion({bool more = false}) async {
    if (!SyncService.instance.isConfigured) return;
    try {
      final before = more && _discussion.isNotEmpty ? (_discussion.last['id'] as num).toInt() : null;
      final r = await EngagementService.instance.discussion(_id, beforeId: before);
      if (!mounted) return;
      setState(() {
        _discussion = more ? [..._discussion, ...r.items] : r.items;
        _more = r.more;
        _discussionLoaded = true;
        _discussionFailed = false;
      });
    } catch (_) {
      if (mounted) setState(() => _discussionFailed = true);
    }
  }

  Map<String, dynamic>? _one(EngageKind k) => _mine[EngagementService.okey(_id, k)];

  Iterable<Map<String, dynamic>> _all(EngageKind k) =>
      _mine.entries.where((e) => e.key.startsWith('$_id:${k.wire}:')).map((e) => e.value);

  Future<bool> _ensureSignedIn() async {
    if (AuthService.instance.signedIn) return true;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SignInPage()));
    return AuthService.instance.signedIn;
  }

  static const _errors = {
    'limit': 'You have already proposed $kAltDatesPerEventMax other dates for this event.',
    'same_date': 'That is the date already on the card.',
    'not_recent': '"I was there" is only for events of the last $kWitnessYears years.',
    'not_found': 'This event is no longer available.',
  };

  Future<void> _submit(EngageKind kind, Map<String, Object?> fields, String label) async {
    if (_busy) return;
    if (!await _ensureSignedIn()) return;
    setState(() => _busy = true);
    try {
      final r = await EngagementService.instance.submit(_id, kind, fields);
      if (!mounted) return;
      final String msg;
      if (r.error != null) {
        msg = _errors[r.error] ?? 'Not saved (${r.error})';
      } else if (!r.sent) {
        msg = '$label saved · will send when you are online';
      } else if (r.estimatedPoints > 0) {
        msg = '$label saved · +${r.estimatedPoints} points';
      } else {
        msg = '$label saved';
      }
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(msg)));
      if (kind == EngageKind.comment || kind == EngageKind.witness) unawaited(_loadDiscussion());
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Not saved: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _verdict(bool value) async {
    if (!await _ensureSignedIn() || !mounted) return;
    final f = await showVerdictSheet(context, value: value);
    if (f != null) await _submit(EngageKind.verdict, f, 'Verdict');
  }

  Future<void> _altDate() async {
    if (!await _ensureSignedIn() || !mounted) return;
    final f = await showAltDateSheet(context, defaultYear: widget.event.date.displayYear);
    if (f != null) await _submit(EngageKind.altDate, f, 'Date');
  }

  Future<void> _translate() async {
    if (!await _ensureSignedIn() || !mounted) return;
    final e = widget.event;
    final f = await showTranslateSheet(context, title: e.title, summary: e.summary);
    if (f != null) await _submit(EngageKind.translation, f, 'Translation');
  }

  Future<void> _witness() async {
    if (!await _ensureSignedIn() || !mounted) return;
    final f = await showWitnessSheet(context, existing: _one(EngageKind.witness)?['testimony'] as String?);
    if (f != null) await _submit(EngageKind.witness, f, 'Thank you. Testimony');
  }

  Future<void> _sendComment() async {
    final t = _comment.text.trim();
    if (t.isEmpty) return;
    await _submit(EngageKind.comment, {'text': t}, 'Comment');
    if (mounted && !_busy) _comment.clear();
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.event;
    final g = e.engagement;
    final relevance = (_one(EngageKind.relevance)?['score'] as num?)?.toInt();
    final verdict = _one(EngageKind.verdict)?['value'] as bool?;
    final witnessed = _one(EngageKind.witness) != null;
    final altDates = _all(EngageKind.altDate).length;
    final translations = _all(EngageKind.translation).length;
    final earned = _mine.values.fold<int>(0, (s, m) => s + ((m['points'] as num?)?.toInt() ?? 0));
    final pending = _mine.values.any((m) => m['pending'] == true);

    final stats = <String>[
      if (g.relevanceAvg != null) '★ ${g.relevanceAvg!.toStringAsFixed(1)} (${g.relevanceVotes})',
      if (g.verdictTrue + g.verdictFalse > 0) '${g.verdictTrue} true · ${g.verdictFalse} not true',
      if (g.altDates > 0) '${g.altDates} other date${g.altDates == 1 ? '' : 's'}',
      if (e.witnessCount > 0) '${e.witnessCount} witness${e.witnessCount == 1 ? '' : 'es'}',
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (stats.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(stats.join('   '),
                style: const TextStyle(color: AppColors.onSurfaceMuted, fontSize: 13)),
          ),
        Row(children: [
          const Expanded(
            child: Text('How relevant is this to you?', style: TextStyle(fontWeight: FontWeight.w600)),
          ),
          if (earned > 0 || pending)
            _PointsPill(
              key: const ValueKey('earned'),
              label: pending ? '+$earned pts · sending' : '+$earned pts',
            ),
        ]),
        Row(
          children: [
            for (var s = 1; s <= 5; s++)
              IconButton(
                key: ValueKey('relevance_$s'),
                tooltip: 'Relevance $s of 5',
                visualDensity: VisualDensity.compact,
                onPressed: _busy ? null : () => _submit(EngageKind.relevance, {'score': s}, 'Relevance'),
                icon: Icon(
                  relevance != null && s <= relevance ? Icons.star_rounded : Icons.star_outline_rounded,
                  color: AppColors.pointsAccent,
                  size: 30,
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ChoiceChip(
              key: const ValueKey('verdict_true'),
              avatar: const Icon(Icons.check_circle_outline, size: 18),
              label: const Text('True'),
              selected: verdict == true,
              onSelected: _busy ? null : (_) => _verdict(true),
            ),
            ChoiceChip(
              key: const ValueKey('verdict_false'),
              avatar: const Icon(Icons.cancel_outlined, size: 18),
              label: const Text('Not true'),
              selected: verdict == false,
              onSelected: _busy ? null : (_) => _verdict(false),
            ),
            ActionChip(
              key: const ValueKey('alt_date'),
              avatar: const Icon(Icons.event_note_outlined, size: 18),
              label: Text(altDates > 0 ? 'Other date ($altDates)' : 'Other date'),
              onPressed: _busy || altDates >= kAltDatesPerEventMax ? null : _altDate,
            ),
            ActionChip(
              key: const ValueKey('translate'),
              avatar: const Icon(Icons.translate, size: 18),
              label: Text(translations > 0 ? 'Translate ($translations)' : 'Translate'),
              onPressed: _busy ? null : _translate,
            ),
            if (EngagementService.witnessAllowed(e))
              ChoiceChip(
                key: const ValueKey('witness'),
                avatar: const Icon(Icons.visibility_outlined, size: 18),
                label: Text(witnessed ? 'You were there' : 'I was there'),
                selected: witnessed,
                onSelected: _busy ? null : (_) => _witness(),
              ),
          ],
        ),
        const SizedBox(height: 20),
        Text(
          g.comments > 0 ? 'DISCUSSION (${g.comments})' : 'DISCUSSION',
          style: const TextStyle(
            fontSize: 12,
            letterSpacing: 1.2,
            fontWeight: FontWeight.w700,
            color: AppColors.accent,
          ),
        ),
        const SizedBox(height: 6),
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(
            child: TextField(
              key: const ValueKey('comment'),
              controller: _comment,
              maxLength: 1000,
              minLines: 1,
              maxLines: 4,
              decoration: const InputDecoration(hintText: 'Add a comment', counterText: ''),
            ),
          ),
          IconButton(
            key: const ValueKey('comment_send'),
            tooltip: 'Send',
            onPressed: _busy ? null : _sendComment,
            icon: const Icon(Icons.send_rounded, color: AppColors.primary),
          ),
        ]),
        if (_discussionFailed)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('Comments could not be loaded.', style: TextStyle(color: AppColors.onSurfaceMuted)),
          )
        else if (_discussionLoaded && _discussion.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('No comments yet.', style: TextStyle(color: AppColors.onSurfaceMuted)),
          ),
        for (final d in _discussion) _DiscussionTile(item: d),
        if (_more)
          TextButton(onPressed: () => _loadDiscussion(more: true), child: const Text('Older comments')),
      ],
    );
  }
}

class _DiscussionTile extends StatelessWidget {
  const _DiscussionTile({required this.item});
  final Map<String, dynamic> item;

  @override
  Widget build(BuildContext context) {
    final witness = item['kind'] == 'witness';
    final text = (witness ? item['testimony'] : item['text']) as String? ?? '';
    final when = (item['created_at'] as String? ?? '').split('T').first;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          if (witness) ...[
            const Icon(Icons.visibility_outlined, size: 15, color: AppColors.accent),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              '${item['author'] ?? 'Reader'}${witness ? ' was there' : ''}',
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 8),
          Text(when, style: const TextStyle(color: AppColors.onSurfaceMuted, fontSize: 12)),
        ]),
        const SizedBox(height: 2),
        Text(text, style: const TextStyle(height: 1.35)),
      ]),
    );
  }
}

/// The points this reader earned on the event.
class _PointsPill extends StatelessWidget {
  const _PointsPill({super.key, required this.label});
  final String label;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(color: AppColors.pointsBg, borderRadius: BorderRadius.circular(999)),
        child: Text(label,
            style: const TextStyle(color: AppColors.pointsFg, fontSize: 12, fontWeight: FontWeight.w600)),
      );
}
