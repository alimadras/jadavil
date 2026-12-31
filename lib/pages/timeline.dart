import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'package:jadavil/calendar/hijri.dart';
import 'package:jadavil/pages/event_detail.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/services/timeline_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/timeline/time_axis.dart';
import 'package:jadavil/timeline/timeline_item.dart';
import 'package:jadavil/timeline/timeline_lod.dart';

/// Zoomable timeline. Pinch (or scroll, or the buttons) to zoom from millennia to days,
/// drag to pan. Zoomed out, each stretch of the axis shows only its most
/// relevant event; zooming in reveals the smaller stories. Filter by kind
/// and place, or split into one lane per region to compare them. Readers
/// approved for the Fatimi section start with two timelines, the Fatimi one
/// above the rest of history ([_SectionView]).
class Timeline extends StatefulWidget {
  const Timeline({super.key, this.initialStart, this.initialEnd, this.section});

  /// Show one section only (the Fatimi history page).
  final String? section;

  /// The first view, as JDNs (tests); by default 3000 BCE to today.
  final double? initialStart, initialEnd;

  @override
  State<Timeline> createState() => _TimelineState();
}

/// How an approved reader sees the two histories on the main timeline.
enum _SectionView {
  /// The Fatimi timeline above, everything else below (the default).
  both('Two timelines'),
  fatimi('Fatimi only'),

  /// One timeline holding both.
  combined('Combined');

  const _SectionView(this.label);
  final String label;
}

class _TimelineState extends State<Timeline> {
  static const _bucketPx = 120.0;
  static const _minSpan = 14.0;
  static const _maxSpan = 8000 * 365.25;
  static final double _minJdn = westernToJdn(-4000, 1, 1).toDouble();
  static final double _today = jdnOfDateTime(DateTime.now()).toDouble();
  static final double _defaultStart = westernToJdn(-2999, 1, 1).toDouble();

  late double _start = widget.initialStart ?? _defaultStart;
  late double _end = widget.initialEnd ?? _today + 365 * 10;
  AxisCalendar _cal = AxisCalendar.western;
  late TimelineFilter _filter = TimelineFilter(section: widget.section);
  bool _lanes = false;
  _SectionView _view = _SectionView.both;
  late bool _approved = AuthService.instance.fatimidApproved;
  double _width = 360;
  Timer? _debounce;

  // Gesture state.
  double _s0 = 0, _span0 = 1, _f0 = 0;

  @override
  void initState() {
    super.initState();
    TimelineService.instance.version.addListener(_onData);
    AuthService.instance.addListener(_onAuth);
    _fetchSoon(immediate: true);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    TimelineService.instance.version.removeListener(_onData);
    AuthService.instance.removeListener(_onAuth);
    super.dispose();
  }

  void _onData() {
    if (mounted) setState(() {});
  }

  /// Access to the Fatimi section came or went: other timelines to show.
  void _onAuth() {
    final now = AuthService.instance.fatimidApproved;
    if (!mounted || now == _approved) return;
    setState(() => _approved = now);
    _fetchSoon(immediate: true);
  }

  /// The main timeline of an approved reader: they choose a [_SectionView].
  bool get _choosesView => widget.section == null && _approved;

  /// With both timelines on, places narrow and split the other one only; the
  /// Fatimi timeline stays whole beside it.
  List<({String? name, TimelineFilter filter})> get _laneList {
    if (!_choosesView) return _byRegion(_filter);
    return switch (_view) {
      _SectionView.both => [
          (name: 'Fatimi history', filter: TimelineFilter(categories: _filter.categories, section: 'fatimid')),
          ..._byRegion(_filter.inSection('general'), name: 'Other history'),
        ],
      _SectionView.fatimi => _byRegion(_filter.inSection('fatimid')),
      _SectionView.combined => _byRegion(_filter),
    };
  }

  /// One lane per chosen region when comparing them, else one lane.
  List<({String? name, TimelineFilter filter})> _byRegion(TimelineFilter f, {String? name}) {
    if (_lanes && f.regions.length >= 2) {
      final regions = f.regions.toList()..sort();
      return [for (final r in regions.take(4)) (name: r, filter: f.lane(r))];
    }
    return [(name: name, filter: f)];
  }

  void _fetchSoon({bool immediate = false}) {
    _debounce?.cancel();
    void go() {
      for (final l in _laneList) {
        unawaited(TimelineService.instance.ensure(l.filter, _start, _end));
      }
    }

    if (immediate) {
      go();
    } else {
      _debounce = Timer(const Duration(milliseconds: 250), go);
    }
  }

  void _setView(double start, double span) {
    span = span.clamp(_minSpan, _maxSpan);
    final maxJdn = _today + 365 * 50;
    start = start.clamp(_minJdn, math.max(_minJdn, maxJdn - span));
    setState(() {
      _start = start;
      _end = start + span;
    });
    _fetchSoon();
  }

  /// Zoom by [factor] (< 1 zooms in) keeping the day under [x] in place.
  void _zoom(double factor, double x) {
    final span = _end - _start;
    final at = _start + x / _width * span;
    final newSpan = (span * factor).clamp(_minSpan, _maxSpan);
    _setView(at - x / _width * newSpan, newSpan);
  }

  void _onScaleStart(ScaleStartDetails d) {
    _s0 = _start;
    _span0 = _end - _start;
    _f0 = d.localFocalPoint.dx;
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    final span = (_span0 / d.scale).clamp(_minSpan, _maxSpan);
    final at = _s0 + _f0 / _width * _span0;
    _setView(at - d.localFocalPoint.dx / _width * span, span);
  }

  Future<void> _open(TimelineItem it) async {
    final e = await SyncService.instance.loadEvent(it.id);
    if (!mounted) return;
    if (e == null) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('That event could not be opened. Try again when you are online.')));
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => EventDetailPage(event: e)));
  }

  Future<void> _editFilters() async {
    final r = await showModalBottomSheet<({TimelineFilter filter, bool lanes})>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _FilterSheet(
        filter: _filter,
        lanes: _lanes,
        fatimiApart: _choosesView && _view == _SectionView.both,
      ),
    );
    if (r == null || !mounted) return;
    setState(() {
      _filter = r.filter.inSection(widget.section);
      _lanes = r.lanes;
    });
    _fetchSoon(immediate: true);
  }

  void _setFilter(TimelineFilter f) {
    setState(() => _filter = f.inSection(widget.section));
    _fetchSoon(immediate: true);
  }

  void _setSectionView(_SectionView v) {
    setState(() => _view = v);
    _fetchSoon(immediate: true);
  }

  String _rangeLabel() {
    int year(double j) => _cal == AxisCalendar.hijri
        ? HijriCalendar.misri.fromJdn(j.floor()).year
        : jdnToWestern(j.floor()).year;
    final a = axisYearLabel(year(_start), _cal), b = axisYearLabel(year(_end), _cal);
    return a == b ? a : '$a – $b';
  }

  @override
  Widget build(BuildContext context) {
    final lanes = _laneList;
    final f = _filter;
    final active = <Widget>[
      for (final c in f.categories)
        _FilterPill(
          label: const {'event': 'Events', 'birth': 'Births', 'death': 'Deaths'}[c] ?? c,
          onDeleted: () => _setFilter(TimelineFilter(
              categories: {...f.categories}..remove(c), regions: f.regions, countries: f.countries)),
        ),
      for (final r in f.regions)
        _FilterPill(
          label: r,
          onDeleted: () => _setFilter(TimelineFilter(
              categories: f.categories, regions: {...f.regions}..remove(r), countries: f.countries)),
        ),
      for (final c in f.countries)
        _FilterPill(
          label: c,
          onDeleted: () => _setFilter(TimelineFilter(
              categories: f.categories, regions: f.regions, countries: {...f.countries}..remove(c))),
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
          child: Row(children: [
            IconButton(
              key: const ValueKey('tl_filters'),
              tooltip: 'Filter by kind and place',
              onPressed: _editFilters,
              icon: Badge(
                isLabelVisible: active.isNotEmpty,
                label: Text('${active.length}'),
                child: const Icon(Icons.tune),
              ),
            ),
            Expanded(
              child: Text(
                _rangeLabel(),
                key: const ValueKey('tl_range'),
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w700, color: AppColors.onSurface),
              ),
            ),
            TextButton(
              key: const ValueKey('tl_calendar'),
              onPressed: () => setState(() => _cal =
                  _cal == AxisCalendar.western ? AxisCalendar.hijri : AxisCalendar.western),
              child: Text(_cal == AxisCalendar.western ? 'CE' : 'AH'),
            ),
            IconButton(
              key: const ValueKey('tl_zoom_out'),
              tooltip: 'Zoom out',
              onPressed: () => _zoom(2, _width / 2),
              icon: const Icon(Icons.zoom_out),
            ),
            IconButton(
              key: const ValueKey('tl_zoom_in'),
              tooltip: 'Zoom in',
              onPressed: () => _zoom(0.5, _width / 2),
              icon: const Icon(Icons.zoom_in),
            ),
            IconButton(
              key: const ValueKey('tl_reset'),
              tooltip: 'All of history',
              onPressed: () => _setView(_defaultStart, _today + 365 * 10 - _defaultStart),
              icon: const Icon(Icons.fit_screen),
            ),
          ]),
        ),
        if (_choosesView)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
            child: SegmentedButton<_SectionView>(
              key: const ValueKey('tl_view'),
              showSelectedIcon: false,
              style: const ButtonStyle(
                visualDensity: VisualDensity.compact,
                textStyle: WidgetStatePropertyAll(TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
              ),
              segments: [
                for (final v in _SectionView.values)
                  ButtonSegment(
                    value: v,
                    label: Text(v.label, maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
              ],
              selected: {_view},
              onSelectionChanged: (s) => _setSectionView(s.first),
            ),
          ),
        if (active.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Wrap(spacing: 6, runSpacing: 4, children: active),
          ),
        ValueListenableBuilder<bool>(
          valueListenable: TimelineService.instance.offline,
          builder: (context, off, _) => off
              ? Container(
                  margin: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppColors.warningBg,
                    border: Border.all(color: AppColors.warningBorder),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Text('Offline: showing the events saved on this phone.',
                      style: TextStyle(color: AppColors.warningFg)),
                )
              : const SizedBox.shrink(),
        ),
        Expanded(
          child: LayoutBuilder(builder: (context, box) {
            _width = box.maxWidth;
            return Listener(
              onPointerSignal: (s) {
                if (s is PointerScrollEvent) _zoom(math.exp(s.scrollDelta.dy / 300), s.localPosition.dx);
              },
              child: GestureDetector(
                key: const ValueKey('tl_canvas'),
                behavior: HitTestBehavior.opaque,
                onScaleStart: _onScaleStart,
                onScaleUpdate: _onScaleUpdate,
                child: _buildCanvas(box.maxWidth, box.maxHeight, lanes),
              ),
            );
          }),
        ),
      ],
    );
  }

  /// Smallest label box, its gap from the axis line, and the largest box a
  /// tall lane grows its labels to (one timeline on a phone).
  static const _labelH = 54.0, _gap = 18.0, _labelMaxH = 140.0, _labelMaxW = 220.0;

  Widget _buildCanvas(double w, double h, List<({String? name, TimelineFilter filter})> lanes) {
    final laneH = math.max(90.0, h / lanes.length);
    // Room for a label on both sides: the axis runs through the middle, the
    // bucket's top event above it and the next one below. Lanes too short
    // for that keep one label above an axis near their bottom.
    final twoSided = laneH >= 2 * (_labelH + _gap) + 20;
    // Labels grow into the room their lane has (taller and, inside their own
    // bucket, wider), so a single timeline fills the page. Which events show
    // stays the same: the buckets don't change.
    final room = twoSided ? laneH / 2 - _gap - 18 - (lanes.length > 1 ? 10 : 0) : laneH - _gap - 40 - (lanes.length > 1 ? 14 : 0);
    final labelH = room.clamp(_labelH, _labelMaxH).toDouble();
    final axisYs = [
      for (var i = 0; i < lanes.length; i++)
        twoSided ? i * laneH + laneH / 2 + (lanes[i].name == null ? 0 : 8) : i * laneH + laneH - 22,
    ];
    final ticks = axisTicks(_start, _end, w, _cal);
    final pxPerDay = w / (_end - _start);
    final laneNodes = <List<LodNode>>[];
    final labels = <Widget>[];
    for (var i = 0; i < lanes.length; i++) {
      final nodes = layoutLod(TimelineService.instance.items(lanes[i].filter),
          start: _start, end: _end, widthPx: w, bucketPx: _bucketPx, labelsPerBucket: twoSided ? 2 : 1);
      laneNodes.add(nodes);
      final axisY = axisYs[i];
      for (final n in nodes.where((n) => n.tier == NodeTier.label)) {
        final bucketW = n.bucketRight - n.bucketLeft;
        final lw = labelH > _labelH
            ? math.min(_labelMaxW, bucketW - 8)
            : math.min(_bucketPx - 8, bucketW - 6);
        final left = (n.x - lw / 2).clamp(n.bucketLeft + 3, n.bucketRight - lw - 3);
        labels.add(Positioned(
          left: left,
          top: n.slot == 0 ? axisY - _gap - labelH : axisY + _gap,
          width: lw,
          child: _NodeLabel(item: n.item, cal: _cal, height: labelH, onTap: () => _open(n.item)),
        ));
      }
      if (lanes[i].name != null) {
        labels.add(Positioned(
          left: 8,
          top: i * laneH + 4,
          child: Text(lanes[i].name!.toUpperCase(),
              style: const TextStyle(
                  fontSize: 11, letterSpacing: 1.1, fontWeight: FontWeight.w700, color: AppColors.accent)),
        ));
      }
    }
    final empty = laneNodes.every((l) => l.isEmpty);
    return Stack(children: [
      Positioned.fill(
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTapUp: (d) {
            // Dots: the nearest within reach on its lane's axis.
            TimelineItem? best;
            var bestD = 18.0;
            for (var i = 0; i < laneNodes.length; i++) {
              final y = axisYs[i];
              for (final n in laneNodes[i]) {
                final dd = (Offset(n.x, y) - d.localPosition).distance;
                if (dd < bestD) {
                  bestD = dd;
                  best = n.item;
                }
              }
            }
            if (best != null) _open(best);
          },
          child: CustomPaint(
            painter: _TimelinePainter(
              ticks: ticks,
              start: _start,
              pxPerDay: pxPerDay,
              lanes: laneNodes,
              laneH: laneH,
              today: _today,
              axisYs: axisYs,
              gap: _gap,
            ),
          ),
        ),
      ),
      ...labels,
      if (empty)
        const Positioned.fill(
          child: IgnorePointer(
            child: Center(
              child: Text('No events here. Zoom out or change the filters.',
                  style: TextStyle(color: AppColors.onSurfaceMuted)),
            ),
          ),
        ),
    ]);
  }
}

Color _tierColor(double relevance) => switch (relevanceTier(relevance)) {
      1 => AppColors.timelineTier1,
      2 => AppColors.timelineTier2,
      _ => AppColors.timelineTier3,
    };

class _NodeLabel extends StatelessWidget {
  const _NodeLabel({required this.item, required this.cal, required this.onTap, this.height = 54});
  final TimelineItem item;
  final AxisCalendar cal;
  final VoidCallback onTap;

  /// Box height: 54 normally, more when the lane has room.
  final double height;

  String get _when {
    if (cal == AxisCalendar.hijri) {
      return axisYearLabel(HijriCalendar.misri.fromJdn(item.jdn).year, cal);
    }
    final y = item.year;
    if (y == null) return '';
    final s = y < 0 ? '${-y} BCE' : '$y';
    return item.precision == 'approximate' ? 'c. $s' : s;
  }

  @override
  Widget build(BuildContext context) {
    final big = height >= 80;
    final titleSize = big ? 13.5 : 11.5;
    final metaSize = big ? 11.5 : 10.0;
    // As many title lines as fit under the date line.
    final lines = ((height - 10 - metaSize * 1.4 - (big ? 4 : 0)) / (titleSize * 1.25)).floor().clamp(2, 6);
    return GestureDetector(
      key: ValueKey('tl_${item.id}'),
      onTap: onTap,
      child: Container(
        height: height,
        padding: big ? const EdgeInsets.fromLTRB(9, 6, 8, 4) : const EdgeInsets.fromLTRB(7, 4, 6, 4),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(6),
          border: Border(left: BorderSide(color: _tierColor(item.relevance), width: 3)),
          boxShadow: const [BoxShadow(color: Color(0x14000000), blurRadius: 3, offset: Offset(0, 1))],
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_when + (item.placeName == null ? '' : ' · ${item.placeName}'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: metaSize, color: AppColors.onSurfaceMuted)),
          if (big) const SizedBox(height: 4),
          Flexible(
            child: Text(item.title,
                maxLines: lines,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: titleSize, height: 1.2, fontWeight: FontWeight.w600,
                    color: AppColors.onSurface)),
          ),
        ]),
      ),
    );
  }
}

class _TimelinePainter extends CustomPainter {
  _TimelinePainter({
    required this.ticks,
    required this.start,
    required this.pxPerDay,
    required this.lanes,
    required this.laneH,
    required this.today,
    required this.axisYs,
    required this.gap,
  });

  final List<AxisTick> ticks;
  final double start, pxPerDay, laneH, today, gap;
  final List<List<LodNode>> lanes;

  /// Each lane's axis line.
  final List<double> axisYs;

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = AppColors.divider
      ..strokeWidth = 1;
    final axisBottom = lanes.length * laneH;
    for (final t in ticks) {
      final x = (t.jdn - start) * pxPerDay;
      canvas.drawLine(Offset(x, 0), Offset(x, axisBottom), grid..color = AppColors.divider.withValues(alpha: 0.6));
      final tp = TextPainter(
        text: TextSpan(text: t.label, style: const TextStyle(fontSize: 11, color: AppColors.onSurfaceMuted)),
        textDirection: TextDirection.ltr,
      )..layout();
      // Tick labels sit just under each lane's axis, in the gap above the
      // lower labels.
      for (final y in axisYs) {
        tp.paint(canvas, Offset(x + 3, y + 3));
      }
    }
    final todayX = (today - start) * pxPerDay;
    if (todayX >= 0 && todayX <= size.width) {
      canvas.drawLine(Offset(todayX, 0), Offset(todayX, axisBottom),
          Paint()
            ..color = AppColors.accent
            ..strokeWidth = 1.5);
    }
    final axis = Paint()
      ..color = AppColors.primary
      ..strokeWidth = 2;
    final stem = Paint()
      ..color = AppColors.divider
      ..strokeWidth = 1;
    for (var i = 0; i < lanes.length; i++) {
      final y = axisYs[i];
      canvas.drawLine(Offset(0, y), Offset(size.width, y), axis);
      for (final n in lanes[i]) {
        final c = _tierColor(n.item.relevance);
        if (n.tier == NodeTier.label) {
          canvas.drawLine(Offset(n.x, n.slot == 0 ? y - gap : y + gap), Offset(n.x, y), stem);
          canvas.drawCircle(Offset(n.x, y), 6, Paint()..color = c);
          canvas.drawCircle(Offset(n.x, y), 6,
              Paint()
                ..color = AppColors.surface
                ..style = PaintingStyle.stroke
                ..strokeWidth = 2);
        } else {
          canvas.drawCircle(Offset(n.x, y), 3.5, Paint()..color = c.withValues(alpha: 0.75));
        }
      }
    }
  }

  @override
  bool shouldRepaint(_TimelinePainter old) => true;
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({required this.label, required this.onDeleted});
  final String label;
  final VoidCallback onDeleted;

  @override
  Widget build(BuildContext context) => InputChip(
        label: Text(label),
        visualDensity: VisualDensity.compact,
        onDeleted: onDeleted,
      );
}

/// Kinds, regions/countries, and lanes. Returns the new choice on Apply.
class _FilterSheet extends StatefulWidget {
  const _FilterSheet({required this.filter, required this.lanes, this.fatimiApart = false});
  final TimelineFilter filter;
  final bool lanes;

  /// The Fatimi timeline has its own lane, which places don't touch: say so.
  final bool fatimiApart;

  @override
  State<_FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends State<_FilterSheet> {
  late final Set<String> _cats = {...widget.filter.categories};
  late final Set<String> _regions = {...widget.filter.regions};
  late final Set<String> _countries = {...widget.filter.countries};
  late bool _lanes = widget.lanes;
  late final Future<List<Map<String, dynamic>>> _facets = TimelineService.instance.placeFacets();

  void _toggle(Set<String> s, String v) => setState(() => s.contains(v) ? s.remove(v) : s.add(v));

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      maxChildSize: 0.95,
      builder: (context, scroll) => Column(children: [
        Expanded(
          child: ListView(controller: scroll, padding: const EdgeInsets.all(16), children: [
            const Text('Show', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            const SizedBox(height: 8),
            Wrap(spacing: 8, children: [
              for (final c in const {'event': 'Events', 'birth': 'Births', 'death': 'Deaths'}.entries)
                FilterChip(
                  key: ValueKey('tl_cat_${c.key}'),
                  label: Text(c.value),
                  selected: _cats.contains(c.key),
                  onSelected: (_) => _toggle(_cats, c.key),
                ),
            ]),
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text('None selected shows all three.',
                  style: TextStyle(color: AppColors.onSurfaceMuted, fontSize: 12)),
            ),
            const SizedBox(height: 16),
            SwitchListTile(
              key: const ValueKey('tl_lanes'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Compare regions side by side'),
              subtitle: Text(widget.fatimiApart
                  ? 'Splits the other history: one lane per region you pick (up to 4). '
                      'The Fatimi timeline stays whole.'
                  : 'One lane per region you pick (up to 4).'),
              value: _lanes,
              onChanged: (v) => setState(() => _lanes = v),
            ),
            const SizedBox(height: 8),
            const Text('Where', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            FutureBuilder<List<Map<String, dynamic>>>(
              future: _facets,
              builder: (context, snap) {
                if (snap.hasError) {
                  return const Padding(
                    padding: EdgeInsets.all(12),
                    child: Text('Places need a connection.', style: TextStyle(color: AppColors.onSurfaceMuted)),
                  );
                }
                if (!snap.hasData) {
                  return const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()));
                }
                return Column(children: [
                  for (final r in snap.data!)
                    ExpansionTile(
                      key: ValueKey('tl_region_${r['name']}'),
                      tilePadding: EdgeInsets.zero,
                      leading: Checkbox(
                        key: ValueKey('tl_region_check_${r['name']}'),
                        value: _regions.contains(r['name']),
                        onChanged: (_) => _toggle(_regions, r['name'] as String),
                      ),
                      title: Text('${r['name']}'),
                      subtitle: Text('${r['count']} events'),
                      children: [
                        for (final c in ((r['countries'] as List?) ?? const []).take(40))
                          CheckboxListTile(
                            dense: true,
                            value: _countries.contains((c as Map)['name']),
                            onChanged: (_) => _toggle(_countries, c['name'] as String),
                            title: Text('${c['name']}'),
                            secondary: Text('${c['count']}',
                                style: const TextStyle(color: AppColors.onSurfaceMuted)),
                          ),
                      ],
                    ),
                ]);
              },
            ),
          ]),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: Row(children: [
              TextButton(
                onPressed: () => setState(() {
                  _cats.clear();
                  _regions.clear();
                  _countries.clear();
                  _lanes = false;
                }),
                child: const Text('Clear'),
              ),
              const Spacer(),
              FilledButton(
                key: const ValueKey('tl_apply'),
                onPressed: () => Navigator.pop(context, (
                  filter: TimelineFilter(
                      categories: _cats,
                      regions: _regions,
                      countries: _countries),
                  lanes: _lanes,
                )),
                child: const Text('Apply'),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}
