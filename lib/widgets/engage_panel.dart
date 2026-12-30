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
/// reader's relevance mark, corrections (title, date, place; adding a
/// missing place), translation, "I was there", story links, readers'
/// proposals to agree with, and the discussion (comments + testimonies).
///
/// Reading is open to everyone; any action asks a signed-out reader to sign
/// in first. Actions are local-first ([EngagementService]).
class EngagePanel extends StatefulWidget {
  const EngagePanel({super.key, required this.event, this.onEventChanged});

  final HistEvent event;

  /// Called after an action that can change the event itself (status,
  /// promoted translations, applied corrections), so the page re-fetches it.
  final VoidCallback? onEventChanged;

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
  List<Map<String, dynamic>> _trProposals = const [];
  List<Map<String, dynamic>> _corrProposals = const [];
  List<Map<String, dynamic>> _linkProposals = const [];

  int get _id => widget.event.id;

  @override
  void initState() {
    super.initState();
    DBHelper.instance.changes.addListener(_onDbChange);
    AuthService.instance.addListener(_onAuth);
    unawaited(_loadMine());
    unawaited(_loadDiscussion());
    unawaited(_loadProposals());
  }

  Future<void> _loadProposals() async {
    if (!SyncService.instance.isConfigured) return;
    try {
      final p = await EngagementService.instance.proposals(_id);
      if (!mounted) return;
      setState(() {
        _trProposals = [for (final t in (p['translations'] as List? ?? const [])) (t as Map).cast<String, dynamic>()];
        _corrProposals = [for (final a in (p['corrections'] as List? ?? const [])) (a as Map).cast<String, dynamic>()];
        _linkProposals = [for (final a in (p['links'] as List? ?? const [])) (a as Map).cast<String, dynamic>()];
      });
    } catch (_) {}
  }

  void _snack(String msg) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _vote(Map<String, dynamic> p) async {
    if (_busy || !await _ensureSignedIn() || !mounted) return;
    final agree = p['my_vote'] != true;
    setState(() => _busy = true);
    try {
      final pts = await EngagementService.instance.vote((p['id'] as num).toInt(), agree);
      if (!mounted) return;
      _snack(agree ? (pts > 0 ? 'Agreed · +$pts point${pts == 1 ? '' : 's'}' : 'Agreed') : 'Vote withdrawn');
      await _loadProposals();
      widget.onEventChanged?.call();
    } on ApiException catch (e) {
      if (mounted) _snack(e.error == 'own' ? 'You cannot vote for your own proposal.' : 'Not saved (${e.error})');
    } catch (_) {
      if (mounted) _snack('Could not reach Jadavil. Try again when you are online.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Your own proposal, still open: change it. People are fixed in place
  /// (`replaces`); any other field is one per reader, so the re-send does it.
  Future<void> _editProposal(Map<String, dynamic> p) async {
    if (!await _ensureSignedIn() || !mounted) return;
    final f = await showCorrectionSheet(context, event: widget.event, editing: p);
    if (f == null || !mounted) return;
    await _submit(EngageKind.correction, f, 'Change');
    if (mounted && f['replaces'] != null) await _loadMine();
  }

  Future<void> _withdraw(Map<String, dynamic> p, {required bool link}) async {
    if (_busy || !await _ensureSignedIn() || !mounted) return;
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(link ? 'Withdraw this link?' : 'Withdraw this proposal?'),
        content: const Text('It is taken off the list, with the points it earned. You can propose it again later.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep it')),
          TextButton(
              key: const ValueKey('withdraw_confirm'),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Withdraw')),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await EngagementService.instance.withdraw(_id, (p['id'] as num).toInt());
      if (!mounted) return;
      _snack('Withdrawn');
      await _loadMine();
      await _loadProposals();
    } on ApiException catch (e) {
      if (mounted) {
        _snack(e.error == 'applied'
            ? 'It is on the event already. Ask the editors to change it.'
            : 'Not withdrawn (${e.error})');
      }
    } catch (_) {
      if (mounted) _snack('Could not reach Jadavil. Try again when you are online.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _flag(Map<String, dynamic> item) async {
    if (!await _ensureSignedIn() || !mounted) return;
    final reason = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Report this'),
        children: [
          for (final r in const {
            'spam': 'Spam or advertising',
            'abuse': 'Abusive or hateful',
            'off_topic': 'Off topic',
            'false': 'Deliberately false',
          }.entries)
            SimpleDialogOption(
              key: ValueKey('flag_${r.key}'),
              onPressed: () => Navigator.pop(context, r.key),
              child: Text(r.value),
            ),
        ],
      ),
    );
    if (reason == null || !mounted) return;
    try {
      final hidden = await EngagementService.instance.flag((item['id'] as num).toInt(), reason);
      if (!mounted) return;
      _snack(hidden ? 'Reported and hidden. Thank you.' : 'Reported. Thank you.');
      if (hidden) await _loadDiscussion();
    } on ApiException catch (e) {
      if (mounted) _snack(e.error == 'own' ? 'That is your own comment.' : 'Not sent (${e.error})');
    } catch (_) {
      if (mounted) _snack('Could not reach Jadavil. Try again when you are online.');
    }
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
    'limit': 'You have already linked $kLinksPerEventMax events to this one.',
    'same_value': 'That is what the event says already.',
    'not_dated': 'This day comes back every year: it has no date to correct.',
    'same_event': 'Pick another event to link.',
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
        final person = kind == EngageKind.correction && fields['field'] == 'person';
        msg = person && r.error == 'limit'
            ? 'You have proposed $kPersonProposalsMax people for this event already.'
            : person && r.error == 'same_value'
                ? 'That person is on this event already.'
                : r.error == 'applied'
                    ? 'It is on the event already. Ask the editors to change it.'
                    : r.error == 'duplicate'
                        ? 'You proposed that already.'
                        : _errors[r.error] ?? 'Not saved (${r.error})';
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
      if (kind == EngageKind.translation || kind == EngageKind.correction || kind == EngageKind.link) {
        unawaited(_loadProposals());
      }
      if (r.sent && r.error == null && kind != EngageKind.comment && kind != EngageKind.relevance) {
        widget.onEventChanged?.call();
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Not saved: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _correct({CorrectionField? field}) async {
    if (!await _ensureSignedIn() || !mounted) return;
    final f = await showCorrectionSheet(context, event: widget.event, field: field);
    if (f != null) {
      await _submit(EngageKind.correction, f, switch (f['field']) {
        'place' => 'Place',
        'person' => 'Person',
        _ => 'Correction',
      });
    }
  }

  Future<void> _link() async {
    if (!await _ensureSignedIn() || !mounted) return;
    final prefix = '$_id:${EngageKind.link.wire}:e';
    final linked = {
      for (final k in _mine.keys)
        if (k.startsWith(prefix)) int.tryParse(k.substring(prefix.length)),
    }.whereType<int>().toSet();
    final f = await showLinkSheet(context,
        event: widget.event, linked: linked, room: kLinksPerEventMax - _all(EngageKind.link).length);
    if (f == null || !mounted) return;
    final targets = [for (final t in (f['targets'] as List? ?? const [])) (t as num).toInt()];
    if (targets.length == 1) {
      await _submit(EngageKind.link, {'target_id': targets.single, if (f['note'] != null) 'note': f['note']}, 'Story link');
      return;
    }
    if (targets.isEmpty || _busy) return;
    // Several at once: each is its own link (one per target), one message.
    setState(() => _busy = true);
    var saved = 0, queued = 0, points = 0;
    final errors = <String>{};
    try {
      for (final t in targets) {
        final r = await EngagementService.instance
            .submit(_id, EngageKind.link, {'target_id': t, if (f['note'] != null) 'note': f['note']});
        if (r.error != null) {
          errors.add(_errors[r.error] ?? r.error!);
        } else {
          saved++;
          if (!r.sent) queued++;
          points += r.estimatedPoints;
        }
      }
      if (!mounted) return;
      _snack([
        '$saved story links saved',
        if (queued > 0) 'will send when you are online' else if (points > 0) '+$points points',
        if (errors.isNotEmpty) '${targets.length - saved} not saved: ${errors.join(' ')}',
      ].join(' · '));
      unawaited(_loadProposals());
      if (saved > queued) widget.onEventChanged?.call();
    } catch (e) {
      if (mounted) _snack('Not saved: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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
    final witnessed = _one(EngageKind.witness) != null;
    final corrections = _all(EngageKind.correction).length;
    final links = _all(EngageKind.link).length;
    final needsPlace = e.place == null && e.category != EventCategory.observance;
    final translations = _all(EngageKind.translation).length;
    final earned = _mine.values.fold<int>(0, (s, m) => s + ((m['points'] as num?)?.toInt() ?? 0));
    final pending = _mine.values.any((m) => m['pending'] == true);

    final stats = <String>[
      if (g.relevanceAvg != null) '★ ${g.relevanceAvg!.toStringAsFixed(1)} (${g.relevanceVotes})',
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
            if (needsPlace)
              ActionChip(
                key: const ValueKey('add_place'),
                avatar: const Icon(Icons.add_location_alt_outlined, size: 18),
                label: const Text('Add the place'),
                onPressed: _busy ? null : () => _correct(field: CorrectionField.place),
              ),
            ActionChip(
              key: const ValueKey('add_person'),
              avatar: const Icon(Icons.person_add_alt_outlined, size: 18),
              label: const Text('Add a person'),
              onPressed: _busy ? null : () => _correct(field: CorrectionField.person),
            ),
            ActionChip(
              key: const ValueKey('correct'),
              avatar: const Icon(Icons.edit_note, size: 18),
              label: Text(corrections > 0 ? 'Correct ($corrections)' : 'Correct'),
              onPressed: _busy ? null : _correct,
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
            ActionChip(
              key: const ValueKey('link_story'),
              avatar: const Icon(Icons.timeline, size: 18),
              label: Text(links > 0 ? 'Same story ($links)' : 'Same story'),
              onPressed: _busy || links >= kLinksPerEventMax ? null : _link,
            ),
          ],
        ),
        if (_trProposals.isNotEmpty || _corrProposals.isNotEmpty || _linkProposals.isNotEmpty) ...[
          const SizedBox(height: 20),
          const Text(
            "READERS' PROPOSALS",
            style: TextStyle(fontSize: 12, letterSpacing: 1.2, fontWeight: FontWeight.w700, color: AppColors.accent),
          ),
          const Padding(
            padding: EdgeInsets.only(top: 2, bottom: 4),
            child: Text('Agree with the ones you can vouch for. Enough agreement puts them on the event.',
                style: TextStyle(color: AppColors.onSurfaceMuted, fontSize: 12)),
          ),
          for (final t in _trProposals)
            _ProposalTile(
              key: ValueKey('proposal_${t['id']}'),
              icon: Icons.translate,
              title: '${kTranslationLanguages[t['lang']] ?? t['lang']}: ${t['title']}',
              titleDirection: textDirectionFor(t['lang'] as String?),
              proposal: t,
              onVote: _busy ? null : () => _vote(t),
            ),
          for (final c in _corrProposals)
            _ProposalTile(
              key: ValueKey('proposal_${c['id']}'),
              icon: Icons.edit_note,
              title: '${describeCorrection(c['field'] as String?, (c['value'] as Map? ?? const {}).cast())}'
                  '${(c['source'] as Map?)?['title'] == null ? '' : ' · ${(c['source'] as Map)['title']}'}',
              proposal: {...c, 'shown': c['applied'] == true},
              shownLabel: c['decision'] == 'accept' ? 'applied by an editor' : 'applied',
              onVote: _busy || c['decision'] == 'reject' ? null : () => _vote(c),
              // Older apps' other dates can be withdrawn but not edited here.
              onEdit: _busy || c['applied'] == true || c['field'] == null ? null : () => _editProposal(c),
              onWithdraw: _busy || c['applied'] == true ? null : () => _withdraw(c, link: false),
            ),
          for (final l in _linkProposals)
            _ProposalTile(
              key: ValueKey('proposal_${l['id']}'),
              icon: Icons.timeline,
              title: 'Same story as: ${(l['event'] as Map?)?['title'] ?? '?'}'
                  '${(l['event'] as Map?)?['year'] == null ? '' : ' (${(l['event'] as Map)['year']})'}',
              proposal: l,
              shownLabel: 'in the chronology',
              onVote: _busy || l['decision'] == 'reject' ? null : () => _vote(l),
              onWithdraw: _busy || l['shown'] == true ? null : () => _withdraw(l, link: true),
            ),
        ],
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
        for (final d in _discussion) _DiscussionTile(item: d, onFlag: d['mine'] == true ? null : () => _flag(d)),
        if (_more)
          TextButton(onPressed: () => _loadDiscussion(more: true), child: const Text('Older comments')),
      ],
    );
  }
}

class _DiscussionTile extends StatelessWidget {
  const _DiscussionTile({required this.item, this.onFlag});
  final Map<String, dynamic> item;
  final VoidCallback? onFlag;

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
          const Spacer(),
          if (onFlag != null)
            IconButton(
              key: ValueKey('flag_${item['id']}'),
              tooltip: 'Report',
              visualDensity: VisualDensity.compact,
              iconSize: 18,
              onPressed: onFlag,
              icon: const Icon(Icons.outlined_flag, color: AppColors.onSurfaceMuted),
            ),
        ]),
        const SizedBox(height: 2),
        Text(text, style: const TextStyle(height: 1.35)),
      ]),
    );
  }
}

/// A translation, correction or story link someone proposed, with its support and an
/// Agree toggle (not on your own).
class _ProposalTile extends StatelessWidget {
  const _ProposalTile({
    super.key,
    required this.icon,
    required this.title,
    required this.proposal,
    required this.onVote,
    this.titleDirection,
    this.shownLabel = 'on the card',
    this.onEdit,
    this.onWithdraw,
  });

  /// Your own, not yet in force: change it / take it back (null hides).
  final VoidCallback? onEdit;
  final VoidCallback? onWithdraw;
  final String shownLabel;
  final IconData icon;
  final String title;
  final Map<String, dynamic> proposal;
  final VoidCallback? onVote;
  final TextDirection? titleDirection;

  @override
  Widget build(BuildContext context) {
    final mine = proposal['mine'] == true;
    final agreed = proposal['my_vote'] == true;
    final shown = proposal['shown'] == true;
    final support = (proposal['support'] as num?)?.toDouble() ?? 0;
    final needed = (proposal['needed'] as num?)?.toDouble() ?? 1;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(children: [
        Icon(icon, size: 18, color: AppColors.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, textDirection: titleDirection, style: const TextStyle(fontWeight: FontWeight.w600)),
            Text(
              '${mine ? 'Yours' : proposal['author'] ?? 'Reader'}'
              '${shown ? ' · $shownLabel' : ''}'
              '${proposal['decision'] == 'reject' ? ' · not accepted by the editors' : ''}',
              style: const TextStyle(color: AppColors.onSurfaceMuted, fontSize: 12),
            ),
            const SizedBox(height: 4),
            LinearProgressIndicator(
              value: (support / needed).clamp(0, 1).toDouble(),
              minHeight: 3,
              backgroundColor: AppColors.divider,
              color: AppColors.pointsAccent,
            ),
          ]),
        ),
        const SizedBox(width: 8),
        if (mine && onEdit != null)
          IconButton(
            key: ValueKey('edit_${proposal['id']}'),
            tooltip: 'Edit',
            visualDensity: VisualDensity.compact,
            onPressed: onEdit,
            icon: const Icon(Icons.edit_outlined, size: 20),
          ),
        if (mine && onWithdraw != null)
          IconButton(
            key: ValueKey('withdraw_${proposal['id']}'),
            tooltip: 'Withdraw',
            visualDensity: VisualDensity.compact,
            onPressed: onWithdraw,
            icon: const Icon(Icons.undo, size: 20),
          ),
        if (!mine)
          FilterChip(
            key: ValueKey('agree_${proposal['id']}'),
            label: Text(agreed ? 'Agreed' : 'Agree'),
            selected: agreed,
            onSelected: onVote == null ? null : (_) => onVote!(),
          ),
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
