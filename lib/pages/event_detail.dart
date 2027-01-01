import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:jadavil/calendar/date_format.dart';
import 'package:jadavil/calendar/hijri.dart' show jdnToWestern;
import 'package:jadavil/models/event.dart';
import 'package:jadavil/pages/search.dart';
import 'package:jadavil/services/search_service.dart';
import 'package:jadavil/services/reading_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/chronology_section.dart';
import 'package:jadavil/widgets/date_badge.dart';
import 'package:jadavil/widgets/engage_panel.dart';
import 'package:jadavil/widgets/engage_sheets.dart'
    show formatEngageDate, kTranslationLanguages, textDirectionFor;
import 'package:jadavil/widgets/event_card.dart';
import 'package:jadavil/widgets/linen_background.dart';
import 'package:jadavil/widgets/meanwhile_strip.dart';

/// Full, read-only view of one event: both dates, place, people and every
/// source with its attribution. Shows the cached copy at once and swaps in
/// the server's when it arrives. Fields readers corrected say so, with what
/// the event said before. [ChronologySection] shows the stories the event is
/// part of; [EngagePanel] carries the reader's relevance mark, corrections,
/// translations, "I was there", story links and the discussion.
class EventDetailPage extends StatefulWidget {
  const EventDetailPage({super.key, required this.event, this.bottomBar});

  final HistEvent event;

  /// Under the page: the search browser's earlier / later bar.
  final Widget? bottomBar;

  @override
  State<EventDetailPage> createState() => _EventDetailPageState();
}

class _EventDetailPageState extends State<EventDetailPage> {
  late HistEvent _event = widget.event;
  bool _gone = false;
  bool _original = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    if (!SyncService.instance.isConfigured) return;
    final fresh = await SyncService.instance.loadEvent(_event.id);
    if (!mounted) return;
    setState(() {
      if (fresh == null) {
        _gone = true;
      } else {
        _event = fresh;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String?>(
      valueListenable: ReadingService.instance.lang,
      builder: (context, lang, _) => _buildPage(context, lang),
    );
  }

  Widget _buildPage(BuildContext context, String? lang) {
    final e = _event;
    final tr = _original ? null : e.translationIn(lang);
    final hasTr = e.translationIn(lang) != null;
    final extra = tr != null ? tr.summary : e.extraSummary;
    return Scaffold(
      appBar: AppBar(title: Text(e.category.label)),
      bottomNavigationBar: widget.bottomBar,
      body: LinenBackground(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 40),
          children: [
            if (_gone)
              const _Notice(
                icon: Icons.info_outline,
                text: 'This event has been withdrawn and will disappear on the next sync.',
              ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                YearTag(date: e.date),
                const SizedBox(width: 10),
                Expanded(
                  child: Wrap(spacing: 6, runSpacing: 6, children: [
                    StatusChip(status: e.status),
                    if (e.selected)
                      const Pill(
                        icon: Icons.star_rounded,
                        label: 'Featured',
                        bg: AppColors.pointsBg,
                        fg: AppColors.pointsFg,
                      ),
                  ]),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              tr?.title ?? e.title,
              textDirection: tr == null ? null : textDirectionFor(lang),
              style: const TextStyle(
                fontSize: 21,
                height: 1.3,
                fontWeight: FontWeight.w700,
                color: AppColors.onSurface,
              ),
            ),
            if (e.correctionOf('title') != null)
              _CorrectedNote(
                key: const ValueKey('corrected_title'),
                text: 'Title corrected by ${_by(e.correctionOf('title')!)} · originally '
                    '"${e.correctionOf('title')!.originalTitle ?? '?'}"',
                correction: e.correctionOf('title')!,
              ),
            const SizedBox(height: 12),
            if (e.date.jdn != null)
              Align(
                alignment: Alignment.centerLeft,
                child: DateBadge(
                  jdn: e.date.jdn!,
                  precision: e.date.precision,
                  applyAdjust: false,
                ),
              )
            else
              Text(
                'Every year on ${e.date.day} ${kWesternMonths[e.date.month - 1]}',
                style: const TextStyle(
                    fontWeight: FontWeight.w600, color: AppColors.onSurfaceMuted),
              ),
            if (hasTr)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const ValueKey('toggle_original'),
                  style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
                  icon: const Icon(Icons.translate, size: 16),
                  label: Text(_original
                      ? 'Show the ${kTranslationLanguages[lang] ?? lang} translation'
                      : '${e.translationIn(lang)!.seeded ? 'Machine translation' : 'Translated by readers'} · show the original'),
                  onPressed: () => setState(() => _original = !_original),
                ),
              ),
            if (e.correctionOf('date') != null)
              _CorrectedNote(
                key: const ValueKey('corrected_date'),
                text: 'Date corrected by ${_by(e.correctionOf('date')!)} · originally recorded as '
                    '${_originalDate(e.correctionOf('date')!.originalMap)}',
                correction: e.correctionOf('date')!,
              ),
            if (e.altDates.isNotEmpty) ...[
              const SizedBox(height: 10),
              _AltDates(claims: e.altDates),
            ],
            if (extra != null) ...[
              const SizedBox(height: 14),
              Text(extra,
                  textDirection: tr == null ? null : textDirectionFor(lang),
                  style: const TextStyle(fontSize: 15, height: 1.4)),
            ],
            if (e.details != null && e.details!.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                e.details!,
                style: const TextStyle(
                    fontSize: 14, height: 1.45, color: AppColors.onSurfaceMuted),
              ),
            ],
            const _Heading('Where'),
            if (e.place != null)
              _PlaceTile(place: e.place!, onSearch: () => _searchFor(context, SearchQuery(place: e.place!.name)))
            else
              _Notice(
                icon: Icons.wrong_location_outlined,
                text: e.category == EventCategory.observance
                    ? 'No location recorded.'
                    : 'No location recorded yet. Know where it happened? Use "Add the place" below.',
              ),
            if (e.correctionOf('place') != null)
              _CorrectedNote(
                key: const ValueKey('corrected_place'),
                text: e.correctionOf('place')!.originalMap == null
                    ? 'Place added by ${_by(e.correctionOf('place')!)}'
                    : 'Place corrected by ${_by(e.correctionOf('place')!)} · originally '
                        '${Place.fromJson(e.correctionOf('place')!.originalMap!).label}',
                correction: e.correctionOf('place')!,
              ),
            if (e.people.isNotEmpty) ...[
              const _Heading('People'),
              for (final p in e.people)
                ListTile(
                  key: ValueKey('person_search_${p.name}'),
                  contentPadding: EdgeInsets.zero,
                  onTap: () => _searchFor(context, SearchQuery(person: p.name)),
                  leading: const Icon(Icons.person_outline),
                  title: Text(p.name),
                  subtitle: p.description == null && p.added == null
                      ? null
                      : Text(
                          [
                            if (p.description != null) p.description!,
                            if (p.added != null) 'added by ${_by(p.added!)}',
                            if (p.added != null)
                              ...p.added!.sources.map((s) => s['title']).whereType<String>().map((t) => 'source: $t'),
                          ].join(' · '),
                          key: p.added == null ? null : ValueKey('added_person_${p.id}'),
                        ),
                  trailing: p.wikiUrl == null
                      ? null
                      : IconButton(
                          tooltip: 'Open on Wikipedia',
                          icon: const Icon(Icons.open_in_new, size: 20),
                          onPressed: () => _open(context, p.wikiUrl!),
                        ),
                ),
            ],
            const _Heading('Sources'),
            for (final s in e.sources)
              _SourceTile(
                source: s,
                onSearch: sourceSearchTerm(s) == null
                    ? null
                    : () => _searchFor(context, SearchQuery(source: sourceSearchTerm(s))),
              ),
            if (e.place != null || e.people.isNotEmpty || e.sources.isNotEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text('Tap a place, person or source for its other events, oldest first.',
                    style: TextStyle(fontSize: 12, color: AppColors.onSurfaceMuted)),
              ),
            if (e.sources.isEmpty)
              const Text('No sources recorded.',
                  style: TextStyle(color: AppColors.onSurfaceMuted)),
            MeanwhileStrip(key: ValueKey('meanwhile-${e.id}'), event: e),
            ChronologySection(key: ValueKey('chronology-${e.id}'), eventId: e.id),
            const _Heading('Your take'),
            EngagePanel(key: ValueKey('engage-${e.id}'), event: e, onEventChanged: _reload),
          ],
        ),
      ),
    );
  }
}

void _searchFor(BuildContext context, SearchQuery q) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => SearchPage(initial: q)));

/// What a source is searched by: a book by its title, an article by the
/// site or paper it appeared in, a Wikipedia page by its name.
String? sourceSearchTerm(Source s) {
  if (s.kind == 'citation:book' || s.isWikipedia) return s.title;
  return s.work ?? s.publisher ?? s.title;
}

Future<void> _open(BuildContext context, String url) async {
  final uri = Uri.tryParse(url);
  final ok = uri != null &&
      (uri.scheme == 'https' || uri.scheme == 'http') &&
      await launchUrl(uri, mode: LaunchMode.externalApplication);
  if (!ok && context.mounted) {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Could not open the link')));
  }
}

String _by(AppliedCorrection c) => c.byAdmin ? 'the editors' : 'readers';

/// "15 March 44 BCE" for a correction's original date (payload `date` map).
String _originalDate(Map<String, dynamic>? d) {
  final jdn = (d?['jdn'] as num?)?.toInt();
  if (jdn == null) return 'no date';
  final p = DatePrecision.values.firstWhere((x) => x.name == d?['precision'], orElse: () => DatePrecision.day);
  return formatWestern(jdnToWestern(jdn), precision: p);
}

/// A small note under a field readers (or the editors) corrected: what it
/// said before, and the sources behind the correction.
class _CorrectedNote extends StatelessWidget {
  const _CorrectedNote({super.key, required this.text, required this.correction});
  final String text;
  final AppliedCorrection correction;

  @override
  Widget build(BuildContext context) {
    final sources = correction.sources.map((s) => s['title']).whereType<String>().toList();
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Padding(
          padding: EdgeInsets.only(top: 1, right: 6),
          child: Icon(Icons.edit_note, size: 16, color: AppColors.accent),
        ),
        Expanded(
          child: Text(
            sources.isEmpty ? text : '$text · source: ${sources.join(', ')}',
            style: const TextStyle(fontSize: 12.5, color: AppColors.onSurfaceMuted, height: 1.35),
          ),
        ),
      ]),
    );
  }
}

/// "Also dated": other dates readers backed with sources.
class _AltDates extends StatelessWidget {
  const _AltDates({required this.claims});
  final List<AltDateClaim> claims;

  @override
  Widget build(BuildContext context) => Container(
        key: const ValueKey('alt_dates'),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.disputedBg,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Also dated', style: TextStyle(fontWeight: FontWeight.w700, color: AppColors.disputedFg)),
          for (final c in claims)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '${formatEngageDate(c.date)}'
                '${c.sources.isEmpty ? '' : ' · ${c.sources.map((s) => s['title']).whereType<String>().join(', ')}'}',
                style: const TextStyle(color: AppColors.disputedFg),
              ),
            ),
        ]),
      );
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 22, bottom: 6),
        child: Text(
          text.toUpperCase(),
          style: const TextStyle(
            fontSize: 12,
            letterSpacing: 1.2,
            fontWeight: FontWeight.w700,
            color: AppColors.accent,
          ),
        ),
      );
}

class _Notice extends StatelessWidget {
  const _Notice({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.warningBg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.warningBorder.withValues(alpha: 0.5)),
        ),
        child: Row(children: [
          Icon(icon, color: AppColors.warningFg, size: 20),
          const SizedBox(width: 10),
          Expanded(
              child: Text(text, style: const TextStyle(color: AppColors.warningFg))),
        ]),
      );
}

class _PlaceTile extends StatelessWidget {
  const _PlaceTile({required this.place, required this.onSearch});
  final Place place;
  final VoidCallback onSearch;

  static String _coord(double v, String pos, String neg) =>
      '${v.abs().toStringAsFixed(4)}° ${v >= 0 ? pos : neg}';

  @override
  Widget build(BuildContext context) {
    final lines = <String>[
      if (place.region != null) place.region!,
      if (place.lat != null && place.lng != null)
        '${_coord(place.lat!, 'N', 'S')}, ${_coord(place.lng!, 'E', 'W')}',
      'Precision: ${place.precision}',
    ];
    return ListTile(
      key: const ValueKey('place_search'),
      contentPadding: EdgeInsets.zero,
      onTap: onSearch,
      leading: const Icon(Icons.place_outlined),
      title: Text(place.label),
      subtitle: Text(lines.join('\n')),
      isThreeLine: lines.length > 1,
      trailing: const Icon(Icons.manage_search, size: 20, color: AppColors.onSurfaceMuted),
    );
  }
}

class _SourceTile extends StatelessWidget {
  const _SourceTile({required this.source, this.onSearch});
  final Source source;
  final VoidCallback? onSearch;

  @override
  Widget build(BuildContext context) {
    final s = source;
    final sub = [
      if (s.citationLine != null) s.citationLine!,
      if (s.attribution != null) s.attribution! else if (s.license != null) 'Licence: ${s.license}',
    ];
    return ListTile(
      contentPadding: EdgeInsets.zero,
      onTap: onSearch,
      leading: Icon(s.isWikipedia ? Icons.public : Icons.menu_book_outlined),
      title: Text(s.title ?? s.kindLabel),
      subtitle: Text([s.kindLabel, ...sub].join('\n')),
      isThreeLine: sub.isNotEmpty,
      trailing: s.url == null
          ? null
          : IconButton(
              tooltip: 'Open source',
              icon: const Icon(Icons.open_in_new, size: 20),
              onPressed: () => _open(context, s.url!),
            ),
    );
  }
}
