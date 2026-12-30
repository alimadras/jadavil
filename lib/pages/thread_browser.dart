import 'dart:async';

import 'package:flutter/material.dart';

import 'package:jadavil/models/event.dart';
import 'package:jadavil/pages/event_detail.dart';
import 'package:jadavil/services/chronology_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/linen_background.dart';

/// Follow one thread through time: the event page with **‹ Earlier · k of N ·
/// Later ›** under it, stepping through the thread's events in date order
/// (the same bar as the search browser). The thread loads once (`thread`
/// op); each event loads as it is reached.
class ThreadBrowser extends StatefulWidget {
  const ThreadBrowser({super.key, required this.kind, required this.id, required this.title, required this.startEventId});

  final ThreadKind kind;
  final int id;
  final String title;
  final int startEventId;

  @override
  State<ThreadBrowser> createState() => _ThreadBrowserState();
}

class _ThreadBrowserState extends State<ThreadBrowser> {
  FullThread? _thread;
  int _i = 0;
  HistEvent? _event;
  bool _failed = false;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_loadThread());
  }

  Future<void> _loadThread() async {
    setState(() => _failed = false);
    try {
      final t = await ChronologyService.instance.thread(widget.kind, widget.id, around: widget.startEventId);
      if (!mounted) return;
      final at = t.events.indexWhere((e) => e.id == widget.startEventId);
      setState(() {
        _thread = t;
        _i = at < 0 ? 0 : at;
      });
      await _loadEvent();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _loadEvent() async {
    final t = _thread;
    if (t == null || t.events.isEmpty) return;
    final seq = ++_seq;
    setState(() => _event = null);
    final e = await SyncService.instance.loadEvent(t.events[_i].id);
    if (!mounted || seq != _seq) return;
    setState(() {
      _event = e;
      _failed = e == null;
    });
  }

  void _step(int by) {
    final t = _thread;
    if (t == null) return;
    final n = _i + by;
    if (n < 0 || n >= t.events.length) return;
    setState(() => _i = n);
    unawaited(_loadEvent());
  }

  Widget _bar() {
    final t = _thread;
    final total = t?.total ?? 0;
    return SafeArea(
      child: Container(
        decoration: const BoxDecoration(
          color: AppColors.surface,
          border: Border(top: BorderSide(color: AppColors.divider)),
        ),
        padding: const EdgeInsets.all(4),
        child: Row(children: [
          TextButton.icon(
            key: const ValueKey('thread_prev'),
            onPressed: t != null && _i > 0 ? () => _step(-1) : null,
            icon: const Icon(Icons.chevron_left),
            label: const Text('Earlier'),
          ),
          Expanded(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(t == null ? '…' : '${t.offset + _i + 1} of $total',
                  key: const ValueKey('thread_pos'),
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
              Text(t?.title ?? widget.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11, color: AppColors.onSurfaceMuted)),
            ]),
          ),
          Directionality(
            textDirection: TextDirection.rtl,
            child: TextButton.icon(
              key: const ValueKey('thread_next'),
              onPressed: t != null && _i + 1 < total ? () => _step(1) : null,
              icon: const Icon(Icons.chevron_left),
              label: const Text('Later'),
            ),
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final e = _event;
    if (e != null) {
      return EventDetailPage(key: ValueKey('thread_event_${e.id}'), event: e, bottomBar: _bar());
    }
    return Scaffold(
      appBar: AppBar(title: Text(widget.title, overflow: TextOverflow.ellipsis)),
      bottomNavigationBar: _bar(),
      body: LinenBackground(
        child: Center(
          child: _failed
              ? Column(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.cloud_off, color: AppColors.accent, size: 36),
                  const SizedBox(height: 8),
                  const Text('The story needs a connection.'),
                  TextButton(
                    key: const ValueKey('thread_retry'),
                    onPressed: _thread == null ? _loadThread : _loadEvent,
                    child: const Text('Try again'),
                  ),
                ])
              : const CircularProgressIndicator(),
        ),
      ),
    );
  }
}
