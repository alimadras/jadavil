/// Mirror of `POINT_RULES` in `tools/admin/_jadavil_engage.php`. The server
/// is the truth (it also applies daily caps); the app uses this only to
/// show an optimistic "+N" before the server answers. Change both together.
class PointRule {
  const PointRule(this.base, {this.bonus = 0, required this.dailyCap});

  final int base;

  /// Verdict: with a source. Witness: with a testimony.
  final int bonus;
  final int dailyCap;
}

enum EngageKind {
  relevance('relevance', PointRule(1, dailyCap: 50)),
  verdict('verdict', PointRule(2, bonus: 3, dailyCap: 100)),
  altDate('alt_date', PointRule(10, dailyCap: 50)),
  translation('translation', PointRule(5, dailyCap: 100)),
  comment('comment', PointRule(2, dailyCap: 20)),
  witness('witness', PointRule(5, bonus: 5, dailyCap: 50)),

  /// A corrected title, date or place (one per field per reader); the
  /// server adds [kCorrectionAppliedBonus] once readers' support applies it.
  correction('correction', PointRule(5, dailyCap: 50)),

  /// "Part of the same story": links two events in their chronology.
  link('link', PointRule(2, dailyCap: 30));

  const EngageKind(this.wire, this.rule);

  /// The `kind` the server uses.
  final String wire;
  final PointRule rule;

  static EngageKind? parse(String? s) {
    for (final k in values) {
      if (k.wire == s) return k;
    }
    return null;
  }
}

/// Most alternate dates one reader may propose per event (server: same).
const kAltDatesPerEventMax = 3;

/// Server JDV_RULES['correction']['applied_bonus'] / ['link']['applied_bonus'].
const kCorrectionAppliedBonus = 15;
const kLinkAppliedBonus = 5;

/// Most story links one reader may propose from one event (server: same).
const kLinksPerEventMax = 10;

/// People one reader may propose for one event (server: PERSON_PROPOSALS_MAX).
const kPersonProposalsMax = 10;

/// What a correction can change, with the wire name the server uses.
enum CorrectionField {
  title('title', 'Title'),
  date('date', 'Date'),
  place('place', 'Place'),
  person('person', 'Person');

  const CorrectionField(this.wire, this.label);
  final String wire;
  final String label;

  static CorrectionField? parse(String? s) {
    for (final f in values) {
      if (f.wire == s) return f;
    }
    return null;
  }
}

/// How many years back "I was there" is offered (server default: same).
const kWitnessYears = 100;

/// Badge tiers by all-time points, lowest first. Shown on the leaderboard
/// and the account page.
class BadgeTier {
  const BadgeTier(this.minPoints, this.name, this.meaning);
  final int minPoints;
  final String name;
  final String meaning;
}

const kBadgeTiers = <BadgeTier>[
  BadgeTier(0, 'Taalib', 'student'),
  BadgeTier(100, 'Kaatib', 'scribe'),
  BadgeTier(500, 'Raawi', 'narrator'),
  BadgeTier(2000, 'Muhaqqiq', 'verifier'),
  BadgeTier(10000, 'Muarrikh', 'historian'),
];

BadgeTier badgeFor(int totalPoints) {
  var t = kBadgeTiers.first;
  for (final b in kBadgeTiers) {
    if (totalPoints >= b.minPoints) t = b;
  }
  return t;
}

/// The next tier and the points still needed, or null at the top.
({BadgeTier tier, int needed})? nextBadge(int totalPoints) {
  for (final b in kBadgeTiers) {
    if (b.minPoints > totalPoints) return (tier: b, needed: b.minPoints - totalPoints);
  }
  return null;
}

/// Submitting an event (server POINT_RULES['submit']): on submit, and the
/// bonus when an editor publishes it.
const kSubmitPoints = 10;
const kSubmitApprovalBonus = 25;
