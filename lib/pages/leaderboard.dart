import 'package:flutter/material.dart';

import 'package:jadavil/data/point_rules.dart';
import 'package:jadavil/pages/account.dart';
import 'package:jadavil/pages/sign_in.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/linen_background.dart';

enum BoardPeriod {
  week('This week'),
  month('This month'),
  all('All time');

  const BoardPeriod(this.label);
  final String label;
}

/// Board kinds the app offers (server `LEADERBOARD_KINDS`; supporters
/// arrive with the Support page in Phase 6).
const kBoardKinds = <String, String>{
  'all': 'Everyone',
  'verifiers': 'Verifiers',
  'translators': 'Translators',
  'witnesses': 'Witnesses',
  'discussion': 'Discussion',
};

class BoardRow {
  const BoardRow({required this.rank, required this.name, required this.points, required this.total, this.me = false});
  final int rank;
  final String name;
  final int points;

  /// All-time points, for the badge tier.
  final int total;
  final bool me;

  factory BoardRow.fromJson(Map<String, dynamic> j) => BoardRow(
        rank: (j['rank'] as num).toInt(),
        name: j['name'] as String? ?? 'Reader',
        points: (j['points'] as num?)?.toInt() ?? 0,
        total: (j['total'] as num?)?.toInt() ?? 0,
        me: j['me'] == true,
      );
}

class BoardMe {
  const BoardMe({this.rank, required this.points, required this.visible});
  final int? rank;
  final int points;
  final bool visible;

  factory BoardMe.fromJson(Map<String, dynamic> j) => BoardMe(
        rank: (j['rank'] as num?)?.toInt(),
        points: (j['points'] as num?)?.toInt() ?? 0,
        visible: j['visible'] != false,
      );
}

/// Top readers by points: This week / This month / All time, and by kind
/// of contribution. The signed-in reader's own rank is pinned at the bottom
/// when they are not in the visible list. Online only (it changes too fast
/// to be worth caching).
class LeaderboardPage extends StatefulWidget {
  const LeaderboardPage({super.key});

  @override
  State<LeaderboardPage> createState() => _LeaderboardPageState();
}

class _LeaderboardPageState extends State<LeaderboardPage> {
  BoardPeriod _period = BoardPeriod.all;
  String _kind = 'all';
  List<BoardRow>? _rows;
  BoardMe? _me;
  String? _asOf;
  bool _loading = false;
  bool _failed = false;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    AuthService.instance.addListener(_onAuth);
    _load(initial: true);
  }

  @override
  void dispose() {
    AuthService.instance.removeListener(_onAuth);
    super.dispose();
  }

  late bool _wasSignedIn = AuthService.instance.signedIn;

  void _onAuth() {
    if (AuthService.instance.signedIn != _wasSignedIn) {
      _wasSignedIn = AuthService.instance.signedIn;
      _load();
    }
  }

  /// [initial]: called from initState, where setState must not run.
  Future<void> _load({bool initial = false}) async {
    void set(VoidCallback f) => initial ? f() : setState(f);
    if (!SyncService.instance.isConfigured) {
      set(() => _failed = true);
      return;
    }
    final seq = ++_seq;
    set(() {
      _loading = true;
      _failed = false;
    });
    try {
      final b = await SyncService.instance.call({
        'op': 'leaderboard',
        'period': _period.name,
        'kind': _kind,
        'limit': 100,
      });
      if (!mounted || seq != _seq) return; // a newer tab won
      setState(() {
        _rows = [for (final r in (b['rows'] as List? ?? const [])) BoardRow.fromJson((r as Map).cast())];
        _me = b['me'] is Map ? BoardMe.fromJson((b['me'] as Map).cast()) : null;
        _asOf = b['as_of'] as String?;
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

  void _select({BoardPeriod? period, String? kind}) {
    setState(() {
      _period = period ?? _period;
      _kind = kind ?? _kind;
      // The old rows belong to another tab: never show them under this one.
      _rows = null;
      _me = null;
      _asOf = null;
    });
    _load();
  }

  String get _emptyText => switch (_period) {
        BoardPeriod.week => 'No points earned this week yet.',
        BoardPeriod.month => 'No points earned this month yet.',
        BoardPeriod.all => 'No points earned yet.',
      };

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    final inList = rows?.any((r) => r.me) ?? false;
    return Scaffold(
      appBar: AppBar(title: const Text('Leaderboard')),
      body: LinenBackground(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
              child: SegmentedButton<BoardPeriod>(
                segments: [
                  for (final p in BoardPeriod.values) ButtonSegment(value: p, label: Text(p.label)),
                ],
                selected: {_period},
                showSelectedIcon: false,
                onSelectionChanged: (s) => _select(period: s.first),
              ),
            ),
            SizedBox(
              height: 48,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  for (final e in kBoardKinds.entries)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        key: ValueKey('kind_${e.key}'),
                        label: Text(e.value),
                        selected: _kind == e.key,
                        onSelected: (_) => _select(kind: e.key),
                      ),
                    ),
                ],
              ),
            ),
            if (_loading) const LinearProgressIndicator(minHeight: 2),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _load,
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                  children: [
                    if (_failed && rows == null)
                      _Message(
                        icon: Icons.cloud_off_outlined,
                        text: "Couldn't load the leaderboard.",
                        action: TextButton(onPressed: _load, child: const Text('Try again')),
                      )
                    else if (rows != null && rows.isEmpty)
                      _Message(icon: Icons.emoji_events_outlined, text: _emptyText),
                    for (final r in rows ?? const <BoardRow>[]) _RowTile(row: r),
                    if (_asOf != null && (rows?.isNotEmpty ?? false))
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          'Updated ${_asOf!.substring(11, 16)} UTC · refreshed every few minutes',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: AppColors.onSurfaceMuted, fontSize: 12),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (rows != null && !inList) _MeBar(me: _me, period: _period),
          ],
        ),
      ),
    );
  }
}

class _RowTile extends StatelessWidget {
  const _RowTile({required this.row});
  final BoardRow row;

  @override
  Widget build(BuildContext context) {
    final tier = badgeFor(row.total);
    final top3 = row.rank <= 3;
    return Card(
      color: row.me ? AppColors.pointsBg : null,
      margin: const EdgeInsets.symmetric(vertical: 3),
      child: ListTile(
        key: ValueKey('row_${row.rank}_${row.name}'),
        leading: CircleAvatar(
          backgroundColor: top3 ? AppColors.accent : AppColors.primary,
          foregroundColor: top3 ? AppColors.primary : AppColors.surface,
          child: Text('${row.rank}', style: const TextStyle(fontWeight: FontWeight.w700)),
        ),
        title: Text(row.me ? '${row.name} (you)' : row.name,
            overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(tier.name, style: const TextStyle(color: AppColors.onSurfaceMuted, fontSize: 12)),
        trailing: Text('${row.points}',
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: AppColors.pointsFg)),
      ),
    );
  }
}

/// The reader's own standing, pinned under the list.
class _MeBar extends StatelessWidget {
  const _MeBar({required this.me, required this.period});
  final BoardMe? me;
  final BoardPeriod period;

  @override
  Widget build(BuildContext context) {
    final signedIn = AuthService.instance.signedIn;
    final Widget child;
    if (!signedIn || me == null) {
      child = Row(children: [
        const Expanded(child: Text('Sign in to earn points and join the board.')),
        TextButton(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SignInPage())),
          child: const Text('Sign in'),
        ),
      ]);
    } else if (!me!.visible) {
      child = Row(children: [
        Expanded(child: Text('You are hidden from the board · ${me!.points} pts')),
        TextButton(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AccountPage())),
          child: const Text('Change'),
        ),
      ]);
    } else if (me!.rank == null) {
      child = Text(period == BoardPeriod.all
          ? 'Earn your first points to appear here.'
          : 'No points from you in this period yet.');
    } else {
      child = Row(children: [
        Text('You are #${me!.rank}', style: const TextStyle(fontWeight: FontWeight.w700)),
        const Spacer(),
        Text('${me!.points} pts', style: const TextStyle(fontWeight: FontWeight.w700, color: AppColors.pointsFg)),
      ]);
    }
    return Material(
      key: const ValueKey('me_bar'),
      color: AppColors.pointsBg,
      child: SafeArea(
        top: false,
        child: Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 12), child: child),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.text, this.action});
  final IconData icon;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 48),
        child: Column(children: [
          Icon(icon, size: 40, color: AppColors.onSurfaceMuted),
          const SizedBox(height: 8),
          Text(text, textAlign: TextAlign.center, style: const TextStyle(color: AppColors.onSurfaceMuted)),
          if (action != null) action!,
        ]),
      );
}
