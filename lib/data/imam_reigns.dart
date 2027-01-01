/// The Fatimi Imams in Egypt and North Africa: (name, first year, last year)
/// CE, up to Imam al-Amir, after whom Imam al-Tayyib went into seclusion.
const kImamReigns = [
  ('al-Mahdi', 909, 934),
  ("al-Qa'im", 934, 946),
  ('al-Mansur', 946, 953),
  ("al-Mu'izz", 953, 975),
  ("al-'Aziz", 975, 996),
  ('al-Hakim', 996, 1021),
  ('al-Zahir', 1021, 1036),
  ('al-Mustansir', 1036, 1094),
  ("al-Musta'li", 1094, 1101),
  ('al-Amir', 1101, 1130),
];

/// "In the time of Imam al-Mustansir (1036–1094)"; null outside the reigns
/// and in a year one Imam followed another, where the year cannot tell.
String? imamTimeLabel(int? year) {
  if (year == null) return null;
  for (final (name, from, to) in kImamReigns) {
    if (year > from && year < to) return 'In the time of Imam $name ($from–$to)';
  }
  return null;
}
