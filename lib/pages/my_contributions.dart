import 'dart:async';

import 'package:flutter/material.dart';

import 'package:jadavil/data/point_rules.dart';
import 'package:jadavil/pages/event_detail.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/engagement_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/engage_sheets.dart' show describeCorrection, formatEngageDate, kTranslationLanguages;
import 'package:jadavil/widgets/linen_background.dart';

const _kindLabels = {
  EngageKind.relevance: 'Relevance',
  EngageKind.verdict: 'Verdicts',
  EngageKind.altDate: 'Other dates',
  EngageKind.translation: 'Translations',
  EngageKind.comment: 'Comments',
  EngageKind.witness: 'Witness',
  EngageKind.correction: 'Corrections',
  EngageKind.link: 'Story links',
};

/// Kinds older apps sent: their chip shows only when the reader has some.
const _legacyKinds = {EngageKind.verdict, EngageKind.altDate};

const _kindIcons = {
  EngageKind.relevance: Icons.star_outline_rounded,
  EngageKind.verdict: Icons.fact_check_outlined,
  EngageKind.altDate: Icons.event_note_outlined,
  EngageKind.translation: Icons.translate,
  EngageKind.comment: Icons.chat_bubble_outline,
  EngageKind.witness: Icons.visibility_outlined,
  EngageKind.correction: Icons.edit_note,
  EngageKind.link: Icons.timeline,
};

/// One line describing what the reader did.
String describeContribution(Map<String, dynamic> c) {
  final src = (c['source'] as Map?)?['title'] as String?;
  final withSrc = src == null ? '' : ' · source: $src';
  switch (EngageKind.parse(c['kind'] as String?)) {
    case EngageKind.relevance:
      return 'Relevance ${c['score']} of 5';
    case EngageKind.verdict:
      return '${c['value'] == true ? 'Said it is true' : 'Said it is not true'}$withSrc';
    case EngageKind.altDate:
      final d = c['date'];
      return 'Another date: ${d is Map ? formatEngageDate(d.cast()) : '?'}$withSrc';
    case EngageKind.translation:
      final lang = kTranslationLanguages[c['lang']] ?? c['lang'];
      return 'Translated into $lang: ${c['title'] ?? ''}';
    case EngageKind.comment:
      return '"${c['text'] ?? ''}"';
    case EngageKind.witness:
      final t = c['testimony'] as String?;
      return t == null ? 'You were there' : 'You were there: "$t"';
    case EngageKind.correction:
      return 'Correction · ${describeCorrection(c['field'] as String?, (c['value'] as Map? ?? const {}).cast())}$withSrc';
    case EngageKind.link:
      return 'Linked to another event of the same story';
    case null:
      return '';
  }
}

/// The reader's history: every relevance mark, correction, story link, translation,
/// comment and testimony, with the points each earned, totals per kind,
/// and today's points against the daily limits. Online, paged.
class MyContributionsPage extends StatefulWidget {
  const MyContributionsPage({super.key});

  @override
  State<MyContributionsPage> createState() => _MyContributionsPageState();
}

class _MyContributionsPageState extends State<MyContributionsPage> {
  EngageKind? _kind;
  List<Map<String, dynamic>>? _items;
  List<Map<String, dynamic>> _grants = const [];
  int _grantsTotal = 0;
  Map<String, dynamic> _totals = const {};
  bool _more = false;
  bool _loading = false;
  bool _failed = false;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _load(initial: true);
  }

  Future<void> _load({bool initial = false, bool more = false}) async {
    void set(VoidCallback f) => initial ? f() : setState(f);
    if (!SyncService.instance.isConfigured || !AuthService.instance.signedIn) {
      set(() => _failed = true);
      return;
    }
    final seq = ++_seq;
    set(() {
      _loading = true;
      _failed = false;
    });
    try {
      // Send anything queued first, so the history includes it.
      await EngagementService.instance.drain();
      final before = more && (_items?.isNotEmpty ?? false) ? (_items!.last['id'] as num).toInt() : null;
      final b = await EngagementService.instance.contributions(kind: _kind, beforeId: before);
      if (!mounted || seq != _seq) return;
      final items = [for (final i in (b['items'] as List? ?? const [])) (i as Map).cast<String, dynamic>()];
      setState(() {
        _items = more ? [...?_items, ...items] : items;
        _more = b['more'] == true;
        _totals = (b['totals'] as Map?)?.cast<String, dynamic>() ?? const {};
        if (!more) {
          _grants = [for (final g in (b['grants'] as List? ?? const [])) (g as Map).cast<String, dynamic>()];
          _grantsTotal = (b['grants_total'] as num?)?.toInt() ?? 0;
        }
        _loading = false;
      });
    } catch (_) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _failed = true;
        _loading = false;
      });
    }
  }

  void _filter(EngageKind? k) {
    setState(() {
      _kind = k;
      _items = null;
    });
    _load();
  }

  Future<void> _open(Map<String, dynamic> c) async {
    final ev = (c['event'] as Map).cast<String, dynamic>();
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    final event = ev['available'] == true
        ? await SyncService.instance.loadEvent((ev['id'] as num).toInt())
        : null;
    if (!mounted) return;
    if (event == null) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('That event is no longer available.')));
      return;
    }
    unawaited(nav.push(MaterialPageRoute(builder: (_) => EventDetailPage(event: event))));
  }

  int _count(EngageKind k) => ((_totals[k.wire] as Map?)?['count'] as num?)?.toInt() ?? 0;

  @override
  Widget build(BuildContext context) {
    final user = AuthService.instance.user;
    final items = _items;
    final today = [
      for (final k in EngageKind.values)
        if (((_totals[k.wire] as Map?)?['today'] as num? ?? 0) > 0)
          (k, ((_totals[k.wire] as Map)['today'] as num).toInt(), ((_totals[k.wire] as Map)['cap'] as num).toInt()),
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('My contributions')),
      body: LinenBackground(
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
            children: [
              if (user != null)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('${user.points} points',
                              key: const ValueKey('total_points'),
                              style: const TextStyle(
                                  fontSize: 22, fontWeight: FontWeight.w700, color: AppColors.pointsFg)),
                          Text(badgeFor(user.points).name, style: const TextStyle(color: AppColors.onSurfaceMuted)),
                        ]),
                      ),
                      const Icon(Icons.stars_rounded, color: AppColors.pointsAccent, size: 36),
                    ]),
                  ),
                ),
              ValueListenableBuilder<int>(
                valueListenable: EngagementService.instance.pending,
                builder: (context, n, _) => n == 0
                    ? const SizedBox.shrink()
                    : Card(
                        color: AppColors.warningBg,
                        child: ListTile(
                          key: const ValueKey('pending'),
                          leading: const Icon(Icons.cloud_upload_outlined, color: AppColors.warningFg),
                          title: Text('$n waiting to send'),
                          trailing: TextButton(onPressed: _load, child: const Text('Send now')),
                        ),
                      ),
              ),
              if (today.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
                  child: Text(
                    'Today: ${today.map((t) => '${_kindLabels[t.$1]} ${t.$2} of ${t.$3}${t.$2 >= t.$3 ? ' (limit reached)' : ''}').join(' · ')}',
                    key: const ValueKey('today'),
                    style: const TextStyle(color: AppColors.onSurfaceMuted, fontSize: 12),
                  ),
                ),
              const SizedBox(height: 4),
              SizedBox(
                height: 44,
                child: ListView(scrollDirection: Axis.horizontal, children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(label: const Text('All'), selected: _kind == null, onSelected: (_) => _filter(null)),
                  ),
                  for (final k in EngageKind.values)
                    if (!_legacyKinds.contains(k) || _count(k) > 0)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        key: ValueKey('filter_${k.wire}'),
                        label: Text(_count(k) > 0 ? '${_kindLabels[k]} ${_count(k)}' : _kindLabels[k]!),
                        selected: _kind == k,
                        onSelected: (_) => _filter(k),
                      ),
                    ),
                ]),
              ),
              if (_grants.isNotEmpty && _kind == null)
                Card(
                  key: const ValueKey('grants'),
                  color: AppColors.pointsBg,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('From the editors · +$_grantsTotal points',
                          style: const TextStyle(fontWeight: FontWeight.w700, color: AppColors.pointsFg)),
                      const Text('For data you contributed that Jadavil uses.',
                          style: TextStyle(fontSize: 12, color: AppColors.onSurfaceMuted)),
                      for (final g in _grants)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Expanded(
                              child: Text(
                                  '${g['note'] ?? ''}\n${(g['created_at'] as String? ?? '').split('T').first}',
                                  style: const TextStyle(fontSize: 13, height: 1.35)),
                            ),
                            Text('+${g['points']}',
                                style: const TextStyle(fontWeight: FontWeight.w700, color: AppColors.pointsFg)),
                          ]),
                        ),
                    ]),
                  ),
                ),
              if (_loading && items == null) const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              ),
              if (_failed && items == null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 32),
                  child: Column(children: [
                    const Text("Couldn't load your contributions.",
                        style: TextStyle(color: AppColors.onSurfaceMuted)),
                    TextButton(onPressed: _load, child: const Text('Try again')),
                  ]),
                ),
              if (items != null && items.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 32),
                  child: Text('Nothing here yet. Open any event and mark how relevant it is to start earning points.',
                      textAlign: TextAlign.center, style: TextStyle(color: AppColors.onSurfaceMuted)),
                ),
              for (final c in items ?? const <Map<String, dynamic>>[]) _ContributionTile(item: c, onTap: () => _open(c)),
              if (_more)
                TextButton(
                  onPressed: _loading ? null : () => _load(more: true),
                  child: const Text('Older'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ContributionTile extends StatelessWidget {
  const _ContributionTile({required this.item, required this.onTap});
  final Map<String, dynamic> item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final kind = EngageKind.parse(item['kind'] as String?);
    final ev = (item['event'] as Map?)?.cast<String, dynamic>() ?? const {};
    final available = ev['available'] == true;
    final points = (item['points'] as num?)?.toInt() ?? 0;
    final year = ev['year'] as num?;
    final when = (item['created_at'] as String? ?? '').split('T').first;
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 3),
      child: ListTile(
        onTap: onTap,
        leading: Icon(_kindIcons[kind] ?? Icons.circle_outlined, color: AppColors.primary),
        title: Text(
          available ? '${year == null ? '' : '${year < 0 ? '${-year} BCE' : year} · '}${ev['title']}' : 'Event no longer available',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontWeight: FontWeight.w600,
            color: available ? AppColors.onSurface : AppColors.onSurfaceMuted,
          ),
        ),
        subtitle: Text('${describeContribution(item)}\n$when', maxLines: 3, overflow: TextOverflow.ellipsis),
        isThreeLine: true,
        trailing: Text(points > 0 ? '+$points' : '0',
            style: TextStyle(
                fontWeight: FontWeight.w700, color: points > 0 ? AppColors.pointsFg : AppColors.onSurfaceMuted)),
      ),
    );
  }
}
