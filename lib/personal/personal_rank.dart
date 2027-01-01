import 'dart:math' as math;

import 'package:jadavil/models/event.dart';
import 'package:jadavil/personal/life_field.dart';
import 'package:jadavil/personal/our_story.dart';

/// What the reader's own marks say they care about, built on the phone from
/// the events they marked Interesting / Not interesting (relevance ≥ 4 / ≤ 2),
/// plus where they are. Nothing about it is sent to the server.
///
/// Each feature of a marked event (its country, region, place, people, what
/// they are known for, non-Wikipedia sources and kind) collects +1 per interesting mark and −1
/// per not-interesting one.
class ReaderProfile {
  ReaderProfile({this.homeCountry, this.homeRegion, Map<String, double>? affinity})
      : affinity = affinity ?? {};

  /// Country and region as event places store them (e.g. India, Asia).
  final String? homeCountry;
  final String? homeRegion;

  /// feature key (`country:egypt`, `person:al-mustansir`, …) -> net marks.
  final Map<String, double> affinity;

  factory ReaderProfile.build({
    required Map<int, int> marks,
    required Iterable<HistEvent> markedEvents,
    String? homeCountry,
    String? homeRegion,
  }) {
    final a = <String, double>{};
    for (final e in markedEvents) {
      final s = marks[e.id];
      if (s == null) continue;
      final v = s >= 4 ? 1.0 : (s <= 2 ? -1.0 : 0.0);
      if (v == 0) continue;
      for (final f in featuresOf(e)) {
        a[f] = (a[f] ?? 0) + v;
      }
    }
    return ReaderProfile(homeCountry: homeCountry, homeRegion: homeRegion, affinity: a);
  }

  double netMarks(String feature) => affinity[feature] ?? 0;

  bool get isEmpty => affinity.isEmpty && homeCountry == null && homeRegion == null;
}

String _k(String s) => s.trim().toLowerCase();

String personFeature(Person p) => 'person:${_k(p.name)}';
String fieldFeature(LifeField f) => 'field:${f.name}';

/// The features a reader's taste is learned on. Wikipedia itself is a source
/// of nearly every event, so it says nothing about taste and is left out.
Set<String> featuresOf(HistEvent e) {
  final out = <String>{'kind:${e.category.name}'};
  final p = e.place;
  if (p != null) {
    if (p.country != null) out.add('country:${_k(p.country!)}');
    if (p.region != null) out.add('region:${_k(p.region!)}');
    if (p.precision != 'country') out.add('place:${_k(p.name)}');
  }
  for (final person in e.people) {
    out.add(personFeature(person));
    final field = lifeFieldOf(person.description);
    if (field != LifeField.other) out.add(fieldFeature(field));
  }
  for (final s in e.sources) {
    if (s.isWikipedia) continue;
    final t = s.work ?? s.title;
    if (t != null && t.trim().isNotEmpty) out.add('source:${_k(t)}');
  }
  return out;
}

/// How much each kind of feature counts per net mark.
const _weights = {
  'person': 0.20,
  'place': 0.15,
  'country': 0.12,
  'field': 0.10,
  'source': 0.10,
  'region': 0.05,
  'kind': 0.04,
};

/// The personal score of [e]: the community's relevance, plus
/// - what the reader's own marks say about its people, places, sources, kind;
/// - being in the reader's country (+0.20) or region (+0.08);
/// - how well it is sourced (+0.03 per source, up to 5);
/// - Wikipedia's own pick for the day (+0.10);
/// - how close it is to the story Jadavil tells ([storyCloseness], ≤ 0.85).
/// An event the reader marked Not interesting sinks; one marked
/// Interesting is already known to them and drops a little.
double personalScore(HistEvent e, ReaderProfile profile, {int? myMark}) {
  var s = e.relevance;
  if (e.selected) s += 0.10;
  s += storyCloseness(e);
  s += math.min(e.sources.length, 5) * 0.03;
  for (final f in featuresOf(e)) {
    final n = profile.affinity[f];
    if (n == null || n == 0) continue;
    final w = _weights[f.substring(0, f.indexOf(':'))] ?? 0;
    // tanh: the first few marks matter most, a hundred cannot drown the rest.
    s += w * _tanh(n / 2);
  }
  final p = e.place;
  if (p != null && profile.homeCountry != null && p.country != null &&
      _k(p.country!) == _k(profile.homeCountry!)) {
    s += 0.20;
  } else if (p != null && profile.homeRegion != null && p.region != null &&
      _k(p.region!) == _k(profile.homeRegion!)) {
    s += 0.08;
  }
  if (myMark != null && myMark <= 2) s -= 1.0;
  if (myMark != null && myMark >= 4) s -= 0.05;
  return s;
}

double _tanh(double x) {
  final e2 = math.exp(2 * x);
  return (e2 - 1) / (e2 + 1);
}

/// The day's events for the "Most relevant" tiles: **every Fatimi event
/// first** (for a reader with access; they are never cut), then the best
/// [count] others by [personalScore]. Ties by id. [except] is the card in view.
List<HistEvent> personalTop(
  List<HistEvent> events,
  ReaderProfile profile, {
  Map<int, int> marks = const {},
  int? except,
  int count = 20,
}) {
  final scored = <(HistEvent, double)>[
    for (final e in events)
      if (e.id != except) (e, personalScore(e, profile, myMark: marks[e.id])),
  ];
  int byScore((HistEvent, double) a, (HistEvent, double) b) {
    final c = b.$2.compareTo(a.$2);
    return c != 0 ? c : a.$1.id.compareTo(b.$1.id);
  }

  final fatimid = [for (final x in scored) if (x.$1.section == 'fatimid') x]..sort(byScore);
  final general = [for (final x in scored) if (x.$1.section != 'fatimid') x]..sort(byScore);
  return [for (final x in fatimid) x.$1, for (final x in general.take(count)) x.$1];
}
