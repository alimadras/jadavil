import 'package:flutter/material.dart';

import 'package:jadavil/models/event.dart';
import 'package:jadavil/pages/event_detail.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/event_card.dart';
import 'package:jadavil/widgets/linen_background.dart';
import 'package:jadavil/widgets/quick_engage.dart';

/// The newest entries in Jadavil, whatever their date: a deck like Today's
/// (Interesting / Not interesting, translate, I was there, not true, other
/// date), newest first, loading more as the reader nears the end. Online.
class LatestPage extends StatefulWidget {
  const LatestPage({super.key, this.section});

  /// 'fatimid' inside the Fatimid section; null = everything the reader may see.
  final String? section;

  @override
  State<LatestPage> createState() => _LatestPageState();
}

class _LatestPageState extends State<LatestPage> {
  static const pageSize = 50;

  final _deck = PageController();
  final List<HistEvent> _events = [];
  Map<int, int> _marks = const {};
  bool _more = true;
  int? _beforeId;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadMore();
  }

  @override
  void dispose() {
    _deck.dispose();
    super.dispose();
  }

  Future<void> _loadMore({bool restart = false}) async {
    if (_loading || (!_more && !restart)) return;
    setState(() {
      _loading = true;
      _error = null;
      if (restart) {
        _events.clear();
        _beforeId = null;
        _more = true;
      }
    });
    try {
      final p = await SyncService.instance.loadLatest(
        beforeId: _beforeId,
        limit: pageSize,
        sections: widget.section == null ? null : [widget.section!],
      );
      final fresh = p.events;
      final all = await DBHelper.instance.relevanceMarks();
      if (!mounted) return;
      setState(() {
        _events.addAll(fresh);
        _more = p.more;
        _beforeId = p.beforeId;
        _marks = all;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
    if (restart && _deck.hasClients) _deck.jumpToPage(0);
  }

  void _open(HistEvent e) =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => EventDetailPage(event: e)));

  void _onMarked(HistEvent e, int score) {
    setState(() => _marks = {..._marks, e.id: score});
    final i = _events.indexWhere((x) => x.id == e.id);
    if (i >= 0 && _deck.hasClients) {
      _deck.animateToPage(i + 1, duration: const Duration(milliseconds: 280), curve: Curves.easeOutCubic);
    }
  }

  @override
  Widget build(BuildContext context) {
    final marked = _events.where((e) => _marks.containsKey(e.id)).length;
    return Scaffold(
      appBar: AppBar(title: const Text('Latest entries')),
      body: LinenBackground(
        child: Column(children: [
          if (_events.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 2),
              child: Row(children: [
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: marked / _events.length,
                      minHeight: 6,
                      backgroundColor: AppColors.divider,
                      color: AppColors.accent,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Text('$marked of ${_events.length}${_more ? '+' : ''} marked',
                    key: const ValueKey('latest_marked'),
                    style: const TextStyle(fontSize: 12, color: AppColors.onSurfaceMuted)),
              ]),
            ),
          Expanded(child: _body()),
        ]),
      ),
    );
  }

  Widget _body() {
    if (_events.isEmpty) {
      if (_loading) return const Center(child: CircularProgressIndicator());
      return ListView(padding: const EdgeInsets.all(24), children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(children: [
              Icon(_error == null ? Icons.inbox_outlined : Icons.cloud_off, size: 36, color: AppColors.accent),
              const SizedBox(height: 10),
              Text(_error == null ? 'Nothing new yet.' : 'Latest entries need a connection.',
                  textAlign: TextAlign.center),
              const SizedBox(height: 10),
              OutlinedButton(
                key: const ValueKey('latest_retry'),
                onPressed: () => _loadMore(restart: true),
                child: const Text('Try again'),
              ),
            ]),
          ),
        ),
      ]);
    }
    return RefreshIndicator(
      onRefresh: () => _loadMore(restart: true),
      child: PageView.builder(
        key: const ValueKey('latest_deck'),
        controller: _deck,
        itemCount: _events.length + 1,
        onPageChanged: (i) {
          if (i >= _events.length - 5) _loadMore();
        },
        itemBuilder: (context, i) {
          if (i == _events.length) return _end();
          final e = _events[i];
          return SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              EventCard(
                key: ValueKey('latest_card_${e.id}'),
                event: e,
                compact: true,
                onTap: () => _open(e),
                footer: QuickEngage(event: e, onMarked: (s) => _onMarked(e, s)),
              ),
              Row(children: [
                Text('${i + 1} / ${_events.length}${_more ? '+' : ''}',
                    style: const TextStyle(fontSize: 12, color: AppColors.onSurfaceMuted)),
                const Spacer(),
                TextButton.icon(
                  onPressed: () => _open(e),
                  icon: const Icon(Icons.forum_outlined, size: 16),
                  label: const Text('Details & comments', style: TextStyle(fontSize: 12.5)),
                ),
              ]),
            ]),
          );
        },
      ),
    );
  }

  Widget _end() => ListView(padding: const EdgeInsets.all(24), children: [
        Card(
          key: const ValueKey('latest_end'),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(children: [
              if (_loading || _more)
                const Padding(padding: EdgeInsets.all(8), child: CircularProgressIndicator())
              else ...[
                const Icon(Icons.task_alt, size: 40, color: AppColors.accent),
                const SizedBox(height: 10),
                const Text("You're up to date", style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                const SizedBox(height: 6),
                const Text('That is every entry so far. New ones appear here first.',
                    textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: AppColors.onSurfaceMuted)),
              ],
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text('Could not load more: $_error',
                    style: const TextStyle(fontSize: 12, color: AppColors.onSurfaceMuted)),
                TextButton(onPressed: _loadMore, child: const Text('Try again')),
              ],
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: () => _deck.animateToPage(0, duration: const Duration(milliseconds: 280), curve: Curves.easeOut),
                child: const Text('Back to the newest'),
              ),
            ]),
          ),
        ),
      ]);
}
