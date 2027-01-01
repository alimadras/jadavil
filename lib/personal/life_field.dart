/// What a person is known for, read from their short description
/// ("American baseball player (1914–1999)").
enum LifeField { ruler, faith, science, letters, art, explorer, sport, screen, music, politics, other }

/// The fields most of Wikipedia's births and deaths come from.
const kEverydayFields = {LifeField.sport, LifeField.screen, LifeField.music, LifeField.politics};

RegExp _words(String alternatives) => RegExp('\\b(?:$alternatives)\\b', caseSensitive: false);

/// The first match wins, so a "physicist and politician" is a scientist.
final _patterns = <(LifeField, RegExp)>[
  (
    LifeField.ruler,
    _words(r"king|queen|emperor|empress|sultan|caliph|shah|khan|tsar|czar|pharaoh|monarch|ruler|vizier|"
        r'regent|prime minister|president of|founding father')
  ),
  (
    LifeField.faith,
    _words(r"pope|imam|da'i|dai|saint|theologian|archbishop|bishop|cardinal|rabbi|guru|monk|nun|mystic|"
        r'missionary|jurist|religious leader|catholic church')
  ),
  (
    LifeField.science,
    _words(r'scientist|physicist|chemist|biologist|mathematician|astronomer|physician|engineer|inventor|'
        r'botanist|geologist|zoologist|economist|philosopher|historian|archaeologist|scholar|orientalist')
  ),
  (LifeField.letters, _words(r'writer|author|poet|novelist|playwright|essayist|calligrapher|translator')),
  (LifeField.art, _words(r'architect|painter|sculptor|composer')),
  (LifeField.explorer, _words(r'explorer|navigator|astronaut|cosmonaut|aviator|geographer|traveller|traveler')),
  (
    LifeField.sport,
    _words(r'footballer|cricketer|athlete|player|swimmer|wrestler|boxer|golfer|cyclist|skier|skater|'
        r'gymnast|jockey|rower|sprinter|runner|pitcher|quarterback|goaltender|racing driver|race car driver|'
        r'sportsman|sportswoman|coach|fighter|martial artist|snowboarder|football manager|referee')
  ),
  (
    LifeField.screen,
    _words(r'actor|actress|filmmaker|film director|director|producer|screenwriter|comedian|presenter|'
        r'broadcaster|model|youtuber|streamer|television|internet personality|media personality')
  ),
  (
    LifeField.music,
    _words(r'singer|rapper|songwriter|musician|guitarist|drummer|bassist|pianist|violinist|dj|'
        r'disc jockey|vocalist|saxophonist|trumpeter')
  ),
  (
    LifeField.politics,
    _words(r'politician|senator|congressman|congresswoman|member of parliament|mayor|governor|minister|'
        r'political|lawyer|diplomat|president')
  ),
];

LifeField lifeFieldOf(String? description) {
  final d = description?.trim() ?? '';
  if (d.isEmpty) return LifeField.other;
  for (final (field, pattern) in _patterns) {
    if (pattern.hasMatch(d)) return field;
  }
  return LifeField.other;
}
