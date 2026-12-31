import 'package:jadavil/calendar/date_format.dart';

/// One published event, exactly as the server's event payload
/// (`tools/admin/_jadavil_events.php`, `event_payloads`). Cached locally as
/// the raw JSON, so [toJson] must round-trip [HistEvent.fromJson].
class HistEvent {
  const HistEvent({
    required this.id,
    required this.category,
    required this.section,
    required this.selected,
    required this.lang,
    required this.title,
    required this.summary,
    required this.details,
    required this.date,
    required this.place,
    required this.needsLocation,
    required this.people,
    required this.sources,
    required this.relevance,
    required this.witnessCount,
    this.engagement = const EventEngagement(),
    this.translations = const {},
    this.altDates = const [],
    this.corrections = const {},
    required this.status,
    required this.updatedAt,
  });

  final int id;
  final EventCategory category;
  final String section;
  final bool selected;
  final String lang;
  final String title;
  final String summary;
  final String? details;
  final EventDate date;
  final Place? place;
  final bool needsLocation;
  final List<Person> people;
  final List<Source> sources;
  final double relevance;
  final int witnessCount;

  /// Community counters from the server (relevance marks, verdicts, ...).
  final EventEngagement engagement;

  /// Translations (reader-promoted, else seeded), by language code.
  final Map<String, EventTranslation> translations;

  /// Other dates enough readers backed (from older servers; a date
  /// readers back now becomes the event's date, see [corrections]).
  final List<AltDateClaim> altDates;

  /// Readers' corrections in force, by field (`title`, `date`, `place`):
  /// the event already shows the corrected value; each says what it was.
  final Map<String, AppliedCorrection> corrections;

  AppliedCorrection? correctionOf(String field) => corrections[field];

  /// The translation for [lang], if there is one.
  EventTranslation? translationIn(String? lang) => lang == null ? null : translations[lang];
  final EventStatus status;
  final String updatedAt;

  /// The summary when it says more than the title (Wikipedia event titles
  /// are often the summary itself, minus the full stop).
  String? get extraSummary {
    String norm(String s) => s.trim().replaceAll(RegExp(r'[.…\s]+$'), '');
    final t = norm(title), s = norm(summary);
    if (s.isEmpty || s == t) return null;
    if (title.endsWith('…') && s.startsWith(t.replaceAll('…', ''))) return null;
    return summary;
  }

  /// Sources with a licence (Wikipedia text) need visible attribution.
  Source? get attributionSource {
    for (final s in sources) {
      if (s.license != null) return s;
    }
    return null;
  }

  factory HistEvent.fromJson(Map<String, dynamic> j) => HistEvent(
        id: (j['id'] as num).toInt(),
        category: EventCategory.parse(j['category'] as String?),
        section: j['section'] as String? ?? 'general',
        selected: j['selected'] == true,
        lang: j['lang'] as String? ?? 'en',
        title: j['title'] as String? ?? '',
        summary: j['summary'] as String? ?? '',
        details: j['details'] as String?,
        date: EventDate.fromJson((j['date'] as Map).cast<String, dynamic>()),
        place: j['place'] is Map
            ? Place.fromJson((j['place'] as Map).cast<String, dynamic>())
            : null,
        needsLocation: j['needs_location'] == true,
        people: [
          for (final p in (j['people'] as List? ?? const []))
            Person.fromJson((p as Map).cast<String, dynamic>()),
        ],
        sources: [
          for (final s in (j['sources'] as List? ?? const []))
            Source.fromJson((s as Map).cast<String, dynamic>()),
        ],
        relevance: (j['relevance'] as num?)?.toDouble() ?? 0,
        witnessCount: (j['witness_count'] as num?)?.toInt() ?? 0,
        engagement: j['engagement'] is Map
            ? EventEngagement.fromJson((j['engagement'] as Map).cast<String, dynamic>())
            : const EventEngagement(),
        translations: {
          if (j['translations'] is Map)
            for (final e in (j['translations'] as Map).entries)
              if (e.value is Map)
                e.key as String: EventTranslation.fromJson((e.value as Map).cast<String, dynamic>()),
        },
        altDates: [
          for (final a in (j['alt_dates'] as List? ?? const []))
            if (a is Map) AltDateClaim.fromJson(a.cast<String, dynamic>()),
        ],
        corrections: {
          if (j['corrections'] is Map)
            for (final e in (j['corrections'] as Map).entries)
              if (e.value is Map) e.key as String: AppliedCorrection.fromJson((e.value as Map).cast<String, dynamic>()),
        },
        status: EventStatus.parse(j['status'] as String?),
        updatedAt: j['updated_at'] as String? ?? '',
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'category': category.name,
        'section': section,
        'selected': selected,
        'lang': lang,
        'title': title,
        'summary': summary,
        'details': details,
        'date': date.toJson(),
        'place': place?.toJson(),
        'needs_location': needsLocation,
        'people': [for (final p in people) p.toJson()],
        'sources': [for (final s in sources) s.toJson()],
        'relevance': relevance,
        'witness_count': witnessCount,
        'engagement': engagement.toJson(),
        'translations': {for (final e in translations.entries) e.key: e.value.toJson()},
        'alt_dates': [for (final a in altDates) a.toJson()],
        'corrections': {for (final e in corrections.entries) e.key: e.value.toJson()},
        'status': status.name,
        'updated_at': updatedAt,
      };
}

class EventTranslation {
  const EventTranslation({required this.title, this.summary, this.seeded = false});
  final String title;
  final String? summary;

  /// Machine-made and seeded with the section, not promoted by readers.
  final bool seeded;

  factory EventTranslation.fromJson(Map<String, dynamic> j) =>
      EventTranslation(
          title: j['title'] as String? ?? '', summary: j['summary'] as String?, seeded: j['seeded'] == true);

  Map<String, dynamic> toJson() => {'title': title, 'summary': summary, if (seeded) 'seeded': true};
}

/// An other date that passed the community threshold: the date as the
/// reader entered it ({calendar, year, month?, day?, precision}), its
/// sources and the weight behind it.
class AltDateClaim {
  const AltDateClaim({required this.date, this.sources = const [], this.support = 0});
  final Map<String, dynamic> date;
  final List<Map<String, dynamic>> sources;
  final double support;

  factory AltDateClaim.fromJson(Map<String, dynamic> j) => AltDateClaim(
        date: (j['date'] as Map?)?.cast<String, dynamic>() ?? const {},
        sources: [
          for (final s in (j['sources'] as List? ?? const []))
            if (s is Map) s.cast<String, dynamic>(),
        ],
        support: (j['support'] as num?)?.toDouble() ?? 0,
      );

  Map<String, dynamic> toJson() => {'date': date, 'sources': sources, 'support': support};
}

/// A correction readers (or an editor) applied to one field. [original] is
/// what the event said before: the old title (String), the old date (a
/// payload `date` map without `hijri`), or the old place (a payload `place`
/// map, null when there was none).
class AppliedCorrection {
  const AppliedCorrection({this.original, this.sources = const [], this.support = 0, this.byAdmin = false});
  final Object? original;
  final List<Map<String, dynamic>> sources;
  final double support;
  final bool byAdmin;

  String? get originalTitle => original is String ? original as String : null;
  Map<String, dynamic>? get originalMap => original is Map ? (original as Map).cast<String, dynamic>() : null;

  factory AppliedCorrection.fromJson(Map<String, dynamic> j) => AppliedCorrection(
        original: j['original'],
        sources: [
          for (final s in (j['sources'] as List? ?? const []))
            if (s is Map) s.cast<String, dynamic>(),
        ],
        support: (j['support'] as num?)?.toDouble() ?? 0,
        byAdmin: j['by_admin'] == true,
      );

  Map<String, dynamic> toJson() => {'original': original, 'sources': sources, 'support': support, 'by_admin': byAdmin};
}

/// Server-side engagement counters of an event (`engagement` in the payload).
class EventEngagement {
  const EventEngagement({
    this.relevanceVotes = 0,
    this.relevanceAvg,
    this.verdictTrue = 0,
    this.verdictFalse = 0,
    this.altDates = 0,
    this.translations = 0,
    this.comments = 0,
  });

  final int relevanceVotes;
  final double? relevanceAvg;
  final int verdictTrue;
  final int verdictFalse;
  final int altDates;
  final int translations;
  final int comments;

  static int _i(Object? v) => (v as num?)?.toInt() ?? 0;

  factory EventEngagement.fromJson(Map<String, dynamic> j) => EventEngagement(
        relevanceVotes: _i(j['relevance_votes']),
        relevanceAvg: (j['relevance_avg'] as num?)?.toDouble(),
        verdictTrue: _i(j['verdict_true']),
        verdictFalse: _i(j['verdict_false']),
        altDates: _i(j['alt_dates']),
        translations: _i(j['translations']),
        comments: _i(j['comments']),
      );

  Map<String, dynamic> toJson() => {
        'relevance_votes': relevanceVotes,
        'relevance_avg': relevanceAvg,
        'verdict_true': verdictTrue,
        'verdict_false': verdictFalse,
        'alt_dates': altDates,
        'translations': translations,
        'comments': comments,
      };
}

enum EventCategory {
  event('Event'),
  birth('Birth'),
  death('Death'),
  observance('Observance');

  const EventCategory(this.label);
  final String label;

  static EventCategory parse(String? s) =>
      values.firstWhere((v) => v.name == s, orElse: () => event);
}

enum EventStatus {
  pending('Not yet verified'),
  verified('Verified'),
  disputed('Disputed');

  const EventStatus(this.label);
  final String label;

  static EventStatus parse(String? s) =>
      values.firstWhere((v) => v.name == s, orElse: () => pending);
}

class HijriYmd {
  const HijriYmd(this.y, this.m, this.d);
  final int y, m, d;
}

class EventDate {
  const EventDate({
    required this.year,
    required this.displayYear,
    required this.month,
    required this.day,
    required this.precision,
    required this.calendarOrigin,
    required this.recurring,
    required this.jdn,
    required this.hijri,
  });

  /// Astronomical year (1 BCE = 0); null for recurring observances.
  final int? year;

  /// Historical year (-44 = 44 BCE).
  final int? displayYear;
  final int month;
  final int day;
  final DatePrecision precision;
  final String calendarOrigin;
  final bool recurring;
  final int? jdn;
  final HijriYmd? hijri;

  /// "1776", "44 BCE", or null for a recurring observance.
  String? get yearLabel {
    final y = displayYear;
    if (y == null) return null;
    final s = y < 0 ? '${-y} BCE' : '$y';
    return precision == DatePrecision.approximate ? 'c. $s' : s;
  }

  factory EventDate.fromJson(Map<String, dynamic> j) {
    final h = j['hijri'];
    return EventDate(
      year: (j['year'] as num?)?.toInt(),
      displayYear: (j['display_year'] as num?)?.toInt(),
      month: (j['month'] as num).toInt(),
      day: (j['day'] as num).toInt(),
      precision: DatePrecision.values.firstWhere(
          (p) => p.name == j['precision'],
          orElse: () => DatePrecision.day),
      calendarOrigin: j['calendar_origin'] as String? ?? 'western',
      recurring: j['recurring'] == true,
      jdn: (j['jdn'] as num?)?.toInt(),
      hijri: h is Map
          ? HijriYmd((h['y'] as num).toInt(), (h['m'] as num).toInt(),
              (h['d'] as num).toInt())
          : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'year': year,
        'display_year': displayYear,
        'month': month,
        'day': day,
        'precision': precision.name,
        'calendar_origin': calendarOrigin,
        'recurring': recurring,
        'jdn': jdn,
        'hijri': hijri == null
            ? null
            : {'y': hijri!.y, 'm': hijri!.m, 'd': hijri!.d},
      };
}

class Place {
  const Place({
    required this.id,
    required this.name,
    this.nameAr,
    this.area,
    this.country,
    this.region,
    this.lat,
    this.lng,
    required this.precision,
    this.wikidata,
  });

  final int id;
  final String name;
  final String? nameAr;
  final String? area;
  final String? country;
  final String? region;
  final double? lat;
  final double? lng;

  /// exact | city | region | country
  final String precision;
  final String? wikidata;

  /// "Trenton · United States", without repeating a name.
  String get label {
    final parts = <String>[name];
    for (final p in [area, country]) {
      if (p != null && p.isNotEmpty && !parts.contains(p)) parts.add(p);
    }
    return parts.join(' · ');
  }

  factory Place.fromJson(Map<String, dynamic> j) => Place(
        id: (j['id'] as num).toInt(),
        name: j['name'] as String? ?? '',
        nameAr: j['name_ar'] as String?,
        area: j['area'] as String?,
        country: j['country'] as String?,
        region: j['region'] as String?,
        lat: (j['lat'] as num?)?.toDouble(),
        lng: (j['lng'] as num?)?.toDouble(),
        precision: j['precision'] as String? ?? 'exact',
        wikidata: j['wikidata'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'name_ar': nameAr,
        'area': area,
        'country': country,
        'region': region,
        'lat': lat,
        'lng': lng,
        'precision': precision,
        'wikidata': wikidata,
      };
}

class Person {
  const Person({
    required this.id,
    required this.name,
    this.nameAr,
    this.description,
    this.wikidata,
    this.wikiUrl,
    this.role,
    this.added,
  });

  final int id;
  final String name;

  /// Set when readers added this person (payload `added`): their sources,
  /// support and whether an editor accepted it ([AppliedCorrection.original]
  /// is always null here).
  final AppliedCorrection? added;
  final String? nameAr;
  final String? description;
  final String? wikidata;
  final String? wikiUrl;
  final String? role;

  factory Person.fromJson(Map<String, dynamic> j) => Person(
        id: (j['id'] as num).toInt(),
        name: j['name'] as String? ?? '',
        nameAr: j['name_ar'] as String?,
        description: j['description'] as String?,
        wikidata: j['wikidata'] as String?,
        wikiUrl: j['wiki_url'] as String?,
        role: j['role'] as String?,
        added: j['added'] is Map ? AppliedCorrection.fromJson((j['added'] as Map).cast<String, dynamic>()) : null,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'name_ar': nameAr,
        'description': description,
        'wikidata': wikidata,
        'wiki_url': wikiUrl,
        'role': role,
        if (added != null) 'added': added!.toJson(),
      };
}

/// A source as the server sends it: only `kind` is always present; the
/// other fields depend on the kind (Wikipedia page, book, web, ...).
class Source {
  const Source(this.fields);

  final Map<String, dynamic> fields;

  String get kind => fields['kind'] as String? ?? 'unknown';
  String? get title => _s('title');
  String? get url => _s('url');
  String? get license => _s('license');
  String? get attribution => _s('attribution');
  String? get author => _s('author');
  String? get publisher => _s('publisher');
  String? get date => _s('date');
  String? get page => _s('page');
  String? get isbn => _s('isbn');
  String? get work => _s('work');

  bool get isWikipedia => kind == 'wikipedia';

  /// "Book", "Web", "Wikipedia".
  String get kindLabel {
    final k = kind.startsWith('citation:') ? kind.substring(9) : kind;
    if (k.isEmpty) return 'Source';
    return k[0].toUpperCase() + k.substring(1);
  }

  /// One line for lists: author, work/publisher, date, page.
  String? get citationLine {
    final parts = [
      author,
      work ?? publisher,
      date,
      if (page != null) 'p. $page',
      if (isbn != null) 'ISBN $isbn',
    ].whereType<String>().where((s) => s.isNotEmpty).toList();
    return parts.isEmpty ? null : parts.join(' · ');
  }

  String? _s(String k) {
    final v = fields[k];
    if (v == null) return null;
    final s = v.toString();
    return s.isEmpty ? null : s;
  }

  factory Source.fromJson(Map<String, dynamic> j) =>
      Source(Map<String, dynamic>.from(j));

  Map<String, dynamic> toJson() => fields;
}
