import 'dart:async';

import 'package:flutter/material.dart';

import 'package:jadavil/pages/thread_browser.dart';
import 'package:jadavil/services/chronology_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';

/// The event page's CHRONOLOGY: every thread the event is part of (readers'
/// story links, a shared topic such as a war or a dynasty, a shared person),
/// each as a short run of events in time order with this one marked.
/// Tapping a line opens it in the thread browser; *Follow the story* opens
/// the browser here and steps Earlier / Later through the whole thread.
/// Online; shows nothing when the event is in no thread.
class ChronologySection extends StatefulWidget {
  const ChronologySection({super.key, required this.eventId});
  final int eventId;

  @override
  State<ChronologySection> createState() => _ChronologySectionState();
}

class _ChronologySectionState extends State<ChronologySection> {
  List<ThreadSummary>? _threads;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (!SyncService.instance.isConfigured) return;
    try {
      final t = await ChronologyService.instance.threadsOf(widget.eventId);
      if (mounted) setState(() => _threads = t);
    } catch (_) {
      // Offline: the section stays out of the way.
    }
  }

  void _open(ThreadSummary t, int eventId) => Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ThreadBrowser(kind: t.kind, id: t.id, title: t.title, startEventId: eventId)));

  @override
  Widget build(BuildContext context) {
    final threads = _threads;
    if (threads == null || threads.isEmpty) return const SizedBox.shrink();
    return Column(
      key: const ValueKey('chronology'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Padding(
          padding: EdgeInsets.only(top: 22, bottom: 2),
          child: Text('CHRONOLOGY',
              style: TextStyle(fontSize: 12, letterSpacing: 1.2, fontWeight: FontWeight.w700, color: AppColors.accent)),
        ),
        const Padding(
          padding: EdgeInsets.only(bottom: 6),
          child: Text('What came before and after, in the stories this event is part of.',
              style: TextStyle(fontSize: 12, color: AppColors.onSurfaceMuted)),
        ),
        for (final t in threads) _ThreadCard(thread: t, current: widget.eventId, onOpen: (id) => _open(t, id)),
      ],
    );
  }
}

class _ThreadCard extends StatelessWidget {
  const _ThreadCard({required this.thread, required this.current, required this.onOpen});
  final ThreadSummary thread;
  final int current;
  final ValueChanged<int> onOpen;

  IconData get _icon => switch (thread.kind) {
        ThreadKind.readers => Icons.link,
        ThreadKind.person => Icons.person_outline,
        ThreadKind.topic => Icons.auto_stories_outlined,
        ThreadKind.source => Icons.menu_book_outlined,
      };

  @override
  Widget build(BuildContext context) {
    final t = thread;
    final before = t.position;
    final after = t.total - t.position - 1;
    return Card(
      key: ValueKey('thread_${t.kind.wire}_${t.id}'),
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Icon(_icon, size: 18, color: AppColors.primary),
            const SizedBox(width: 6),
            Expanded(
              child: Text(t.title,
                  maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
            ),
          ]),
          Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 6),
            child: Text(
              [
                if (t.subtitle != null && t.subtitle!.isNotEmpty) t.subtitle!,
                '${t.total} events · $before before, $after after',
              ].join(' · '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: AppColors.onSurfaceMuted),
            ),
          ),
          if (t.offset > 0) const _Dots(),
          for (final e in t.events)
            _ThreadLine(item: e, current: e.id == current, onTap: e.id == current ? null : () => onOpen(e.id)),
          if (t.offset + t.events.length < t.total) const _Dots(),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              key: ValueKey('follow_${t.kind.wire}_${t.id}'),
              onPressed: () => onOpen(current),
              icon: const Icon(Icons.swap_horiz, size: 18),
              label: const Text('Follow the story'),
            ),
          ),
        ]),
      ),
    );
  }
}

class _ThreadLine extends StatelessWidget {
  const _ThreadLine({required this.item, required this.current, this.onTap});
  final ThreadItem item;
  final bool current;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = current ? AppColors.accent : AppColors.primary;
    return InkWell(
      key: ValueKey('thread_line_${item.id}'),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.only(top: 4, right: 8),
            child: Icon(current ? Icons.radio_button_checked : Icons.circle, size: current ? 12 : 7, color: c),
          ),
          SizedBox(
            width: 62,
            child: Text(item.yearLabel,
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c)),
          ),
          Expanded(
            child: Text(item.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 13, height: 1.3, fontWeight: current ? FontWeight.w700 : FontWeight.w400)),
          ),
        ]),
      ),
    );
  }
}

class _Dots extends StatelessWidget {
  const _Dots();

  @override
  Widget build(BuildContext context) => const Padding(
        padding: EdgeInsets.only(left: 2, bottom: 2),
        child: Text('⋮', style: TextStyle(color: AppColors.onSurfaceMuted)),
      );
}
