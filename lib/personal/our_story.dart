import 'package:jadavil/models/event.dart';
import 'package:jadavil/personal/life_field.dart';

/// How close a general event is to the story Jadavil tells: the Fatimi
/// Imamate and the Dawat in Egypt, North Africa, Yemen and India, and the
/// world around them. Plain word lists, so an editor can change them.
///
/// The closest match counts (they do not add up), plus [_landBonus] for
/// having happened in one of the lands.

/// The story itself.
const _heart = r"fatimid|fatimids|fatimi|isma'ili|isma'ilis|ismaili|ismailis|isma'ilism|ismailism|bohra|bohras|"
    r"tayyibi|sulayhid|sulayhids|nizari|qarmatian|qarmatians|karbala|ashura|ahl al-bayt|ali ibn abi talib|"
    r"husayn ibn ali|hasan ibn ali|ja'far al-sadiq|al-azhar|brethren of purity|nasir khusraw|prophet muhammad|"
    r"shia imam|first imam";

/// The dynasties, rulers and faith around it.
const _around = r"abbasid|abbasids|umayyad|umayyads|ayyubid|ayyubids|saladin|mamluk|mamluks|seljuk|seljuks|"
    r"buyid|buyids|aghlabid|aghlabids|zirid|zirids|hamdanid|hamdanids|rasulid|rasulids|zaydi|zaidi|almohad|"
    r"almoravid|safavid|safavids|ottoman sultan|mughal|mughals|delhi sultanate|gujarat sultanate|"
    r"bahmani|deccan sultanate|rajput|maratha|marathas|babur|humayun|aurangzeb|shah jahan|tipu sultan|"
    r"caliph|caliphs|caliphate|rashidun|crusader|crusaders|crusade|crusades|islam|islamic|muslim|muslims|"
    r"quran|qur'an|hajj|sufi|mosque|shia|shi'a|shi'ite";

/// Learning and the sea trade that carried the Dawat.
const _themes = r"indian ocean trade|spice trade|dhow|vasco da gama|east india company|astrolabe|arabic literature|"
    r"arabic language|arabic calligraphy|avicenna|ibn sina|averroes|ibn rushd|ibn khaldun|ibn battuta|"
    r"al-biruni|al-khwarizmi|al-farabi|ibn al-haytham|alhazen|house of wisdom|suez canal|rosetta stone";

/// Its cities and regions, safe to find in running text.
const _places = r"cairo|fustat|kairouan|mahdia|alexandria|sana'a|sanaa|hadhramaut|gujarat|ahmedabad|"
    r"bombay|mumbai|burhanpur|ujjain|jamnagar|siddhpur|khambhat|cambay|mecca|najaf|kufa|baghdad|"
    r"damascus|aleppo|jerusalem|samarra|basra";

/// Names that are also surnames or towns elsewhere: only as an event's place,
/// in one of the lands.
const _ambiguousPlaces = r"medina|surat|aden|acre|tripoli|tunis|sidon|tyre|giza|aswan|luxor|agra|delhi|hyderabad|"
    r"lucknow|udaipur|indore|karachi|salamiyah|palermo";

/// Today's violence is not this story, whatever names it carries.
const _violence = r"hijack|hijacks|hijacked|hijackers|hijacking|terrorist|terrorists|terrorism|bomb|bombs|bomber|"
    r"bombers|bombing|bombings|militant|militants|gunman|gunmen|suicide|insurgent|insurgents|insurgency|massacre|"
    r"shooting|airstrike|airstrikes|explosion|al-qaeda|islamic state|isis|isil|taliban|hamas|hezbollah|jihad|"
    r"jihadist|boko haram|al-shabaab|islamist|islamists|extremist|extremists|protest|protests|civil war";
const _violenceSince = 1945;

/// Countries as Wikidata names them.
const _lands = {
  'egypt', 'yemen', 'india', 'tunisia', 'iraq', 'syria', 'saudi arabia', 'palestine', 'state of palestine', //
  'israel', 'lebanon', 'jordan', 'algeria', 'libya', 'morocco', 'iran', 'pakistan', 'bahrain', 'oman',
};

RegExp _words(String alternatives) => RegExp('\\b(?:$alternatives)\\b', caseSensitive: false);

final _tiers = <(double, RegExp)>[
  (0.80, _words(_heart)), // enough to enter the day's edition by itself
  (0.35, _words(_around)),
  (0.30, _words(_themes)),
  (0.25, _words(_places)),
];
final _ambiguous = _words(_ambiguousPlaces);
final _modernViolence = _words(_violence);

const _placeWeight = 0.25;
const _landBonus = 0.05;

/// From here on an event is plainly part of the story's world.
const kCloseToStory = 0.30;

/// Worked out once per event: a day of hundreds is ranked again after marks.
final _known = <Object, double>{};

/// 0 (none) to 0.85, added to an event's personal score.
double storyCloseness(HistEvent e) {
  final key = (e.id, e.updatedAt, e.category, e.title, e.date.year, e.place?.name, e.place?.country);
  if (_known.length > 5000) _known.clear();
  return _known[key] ??= _closeness(e);
}

double _closeness(HistEvent e) {
  // Being born somewhere, or an actor's or player's place, says nothing.
  final placeless = e.category == EventCategory.birth ||
      (e.category == EventCategory.death &&
          e.people.any((p) => p.role == 'subject' && kEverydayFields.contains(lifeFieldOf(p.description))));
  final place = placeless ? null : e.place;
  final placeName = place?.name ?? '';
  final country = place?.country?.trim().toLowerCase();
  final inLands = country != null && _lands.contains(country);
  final text = [
    e.title,
    e.summary,
    for (final p in e.people) ...[p.name, p.description ?? ''],
    if (inLands) placeName,
  ].join(' \n ').replaceAll(RegExp('[’ʿʾ‘`]'), "'");
  if ((e.date.year ?? 0) >= _violenceSince && _modernViolence.hasMatch(text)) return 0;
  final observance = e.category == EventCategory.observance;
  var best = 0.0;
  for (final (weight, pattern) in _tiers) {
    // A saint's day is not close for having been bishop of Jerusalem.
    if (observance && weight <= _placeWeight) break;
    if (pattern.hasMatch(text)) {
      best = weight;
      break;
    }
  }
  if (best < _placeWeight && inLands && _ambiguous.hasMatch(placeName)) best = _placeWeight;
  return best + (inLands ? _landBonus : 0);
}
