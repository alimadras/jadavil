import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/models/event.dart';
import 'package:jadavil/personal/life_field.dart';
import 'package:jadavil/personal/our_story.dart';
import 'package:jadavil/personal/personal_rank.dart';

/// How many general events the day's short edition holds (Fatimi events come
/// on top of these, all of them).
const kEditionCount = 20;

/// A day's births (and, apart, its deaths) shown without asking: the best
/// known [kLivesKept], where a footballer, an actor, a singer or a politician
/// has to be among the first [kEverydayLivesKept]. A life close to our story
/// (and not in those fields) is always shown.
const kLivesKept = 10;
const kEverydayLivesKept = 3;

/// Net Interesting marks on a field before the reader is taken to follow it.
const _followMarks = 2;

Person? _subject(HistEvent e) {
  for (final p in e.people) {
    if (p.role == 'subject') return p;
  }
  return e.people.isEmpty ? null : e.people.first;
}

/// Ids of the births and deaths of a day that stay hidden until asked for.
/// Ranked within the day, so it holds whatever scale relevance is on.
Set<int> minorLives(List<HistEvent> events, ReaderProfile profile) {
  final out = <int>{};
  for (final kind in const [EventCategory.birth, EventCategory.death]) {
    final lives = [
      for (final e in events)
        if (e.category == kind && e.section != 'fatimid') e,
    ]..sort((a, b) {
        final r = b.relevance.compareTo(a.relevance);
        return r != 0 ? r : a.id.compareTo(b.id);
      });
    for (final (i, e) in lives.indexed) {
      final who = _subject(e);
      final field = lifeFieldOf(who?.description);
      final kept = kEverydayFields.contains(field) ? kEverydayLivesKept : kLivesKept;
      if (i < kept || e.selected) continue;
      if (!kEverydayFields.contains(field) && storyCloseness(e) >= kCloseToStory) continue;
      if (who != null &&
          (profile.netMarks(personFeature(who)) > 0 ||
              (field != LifeField.other && profile.netMarks(fieldFeature(field)) >= _followMarks))) {
        continue;
      }
      out.add(e.id);
    }
  }
  return out;
}

/// The general events of the day's edition, best first: the top [count] by
/// personal score, [minor] lives only when nothing else is left.
List<int> pickEdition(
  List<HistEvent> events,
  ReaderProfile profile, {
  Map<int, int> marks = const {},
  Set<int> minor = const {},
  int count = kEditionCount,
}) {
  List<int> top(bool wantMinor, int n) => [
        for (final e in personalTop(
          [
            for (final e in events)
              if (e.section != 'fatimid' && minor.contains(e.id) == wantMinor) e,
          ],
          profile,
          marks: marks,
          count: n,
        ))
          e.id,
      ];
  final ids = top(false, count);
  return ids.length < count ? [...ids, ...top(true, count - ids.length)] : ids;
}

/// The picked edition of each recent day, on this phone. An edition is picked
/// once: marking its cards teaches the ranking, but must not swap the cards
/// that are still waiting.
class EditionStore {
  const EditionStore();

  // v2: twenty cards, ranked with closeness to our story.
  static const _kKey = 'daily_edition_v2';
  static const _keep = 14;

  Future<Map<String, dynamic>> _all(SharedPreferences prefs) async {
    try {
      final v = jsonDecode(prefs.getString(_kKey) ?? '{}');
      return v is Map ? v.cast<String, dynamic>() : {};
    } on FormatException {
      return {};
    }
  }

  Future<List<int>?> read(String day) async {
    final v = (await _all(await SharedPreferences.getInstance()))[day];
    return v is List ? [for (final id in v) if (id is num) id.toInt()] : null;
  }

  Future<void> write(String day, List<int> ids) async {
    final prefs = await SharedPreferences.getInstance();
    final all = await _all(prefs);
    all.remove(day); // re-added as the newest
    all[day] = ids;
    while (all.length > _keep) {
      all.remove(all.keys.first);
    }
    await prefs.setString(_kKey, jsonEncode(all));
  }
}
