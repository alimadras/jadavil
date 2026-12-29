"""Find dates in text, in the Western or the Hijri calendar.

Stdlib only. Handles:
  Western  "12 March 1095", "March 12, 1095", "12th of March 1095",
           "March 1095", "1095 CE", "44 BC", "c. 970", "1094–1101",
           "1095-03-12", "in 1095"
  Hijri    "15 Rajab 487 AH", "15 Rajab al-Asab 487", "Rajab 487 AH",
           "487 AH", "487 H", "١٥ رجب ٤٨٧ هـ" (Arabic names and digits)

Every match carries a precision (day | month | year | approximate) so an
approximate or year-only date is never presented as exact. Years are
astronomical (1 BCE = 0, 1 BH = 0), like the rest of Jadavil.
"""
from __future__ import annotations

import re
from dataclasses import dataclass, field

_DIGITS = str.maketrans("٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹", "01234567890123456789")

WESTERN_MONTHS = {
    "january": 1, "jan": 1, "february": 2, "feb": 2, "march": 3, "mar": 3, "april": 4, "apr": 4,
    "may": 5, "june": 6, "jun": 6, "july": 7, "jul": 7, "august": 8, "aug": 8,
    "september": 9, "sep": 9, "sept": 9, "october": 10, "oct": 10, "november": 11, "nov": 11,
    "december": 12, "dec": 12,
}

# Transliterations seen in English texts, Bohra usage first. Matched
# case-insensitively, apostrophes and hyphens optional.
HIJRI_MONTHS: list[tuple[int, list[str]]] = [
    (1, ["moharram al-haraam", "muharram al-haram", "moharram", "muharram", "muharam"]),
    (2, ["safar al-muzaffar", "safar"]),
    (3, ["rabi al-awwal", "rabi ul awwal", "rabi ul-awwal", "rabi al-awal", "rabi i", "rabi al-ula", "rabiul awwal",
         "rabi' al-awwal", "rabi' i"]),
    (4, ["rabi al-aakhar", "rabi al-akhar", "rabi al-akhir", "rabi al-thani", "rabi ul akhar", "rabi ul-akhar",
         "rabi ii", "rabi al-aakhir", "rabiul akhar", "rabi' al-thani", "rabi' ii", "rabi' al-akhir"]),
    (5, ["jumada al-ula", "jumada al-oola", "jumada al-awwal", "jumada al-awal", "jumada ul ula", "jumada i",
         "jumadil awwal", "jamadil awwal", "jumad al-ula"]),
    (6, ["jumada al-ukhra", "jumada al-akhira", "jumada al-aakhira", "jumada al-thani", "jumada al-thaniya",
         "jumada ul ukhra", "jumada ii", "jumadil akhar", "jamadil akhar", "jumad al-ukhra"]),
    (7, ["rajab al-asab", "rajab al-murajjab", "rajab"]),
    (8, ["shabaan al-karim", "shaban al-muazzam", "shabaan", "sha'ban", "shaban", "shaaban"]),
    (9, ["ramadaan al-moazzam", "ramadan al-mubarak", "ramadaan", "ramadan", "ramazan", "ramzan"]),
    (10, ["shawwal al-mukarram", "shawwal", "shawal"]),
    (11, ["zilqadah al-haraam", "dhu al-qadah", "dhu al-qa'dah", "dhul qadah", "dhu'l-qa'da", "dhul-qadah",
          "zul qadah", "zilqad", "zilqadah", "zi al-qadah", "dhu al-qida"]),
    (12, ["zilhaj al-haraam", "dhu al-hijjah", "dhul hijjah", "dhu'l-hijja", "dhul-hijjah", "zul hijjah",
          "zilhaj", "zilhajj", "zi al-hijjah", "dhu al-hijja"]),
]
HIJRI_MONTHS_AR: list[tuple[int, list[str]]] = [
    (1, ["محرم الحرام", "محرم"]), (2, ["صفر المظفر", "صفر"]), (3, ["ربيع الأول", "ربيع الاول"]),
    (4, ["ربيع الآخر", "ربيع الاخر", "ربيع الثاني"]), (5, ["جمادى الأولى", "جمادى الاولى"]),
    (6, ["جمادى الآخرة", "جمادى الأخرى", "جمادى الاخرة", "جمادى الثانية"]), (7, ["رجب الأصب", "رجب"]),
    (8, ["شعبان الكريم", "شعبان"]), (9, ["رمضان المعظم", "رمضان"]), (10, ["شوال المكرم", "شوال"]),
    (11, ["ذو القعدة الحرام", "ذو القعدة", "ذي القعدة"]), (12, ["ذو الحجة الحرام", "ذو الحجة", "ذي الحجة"]),
]


def _alt(names: list[str]) -> str:
    out = []
    for n in sorted(names, key=len, reverse=True):
        p = re.escape(n).replace("'", "'?").replace(r"\-", "[- ]?").replace(r"\ ", r"[\s-]+")
        out.append(p)
    return "|".join(out)


_HM = {}
for num, names in HIJRI_MONTHS:
    for n in names:
        _HM[re.sub(r"[^a-z]", "", n)] = num
for num, names in HIJRI_MONTHS_AR:
    for n in names:
        _HM[re.sub(r"\s+", "", n)] = num

H_MONTH = "(?P<hm>" + _alt([n for _, ns in HIJRI_MONTHS for n in ns] + [n for _, ns in HIJRI_MONTHS_AR for n in ns]) + ")"
W_MONTH = r"(?P<wm>" + "|".join(sorted(WESTERN_MONTHS, key=len, reverse=True)) + r")\.?"
DAY = r"(?P<d>[0-3]?\d)(?:st|nd|rd|th)?"
YEAR = r"(?P<y>\d{1,4})"
AH = r"(?P<ah>A\.?\s?H\.?|H\.?(?![a-z])|هـ|ه)"
ERA = r"(?P<era>B\.?\s?C\.?\s?E\.?|B\.?\s?C\.?|A\.?\s?D\.?|C\.?\s?E\.?)"
APPROX = r"(?P<approx>\bc\.\s?|\bca\.\s?|\bcirca\s|\baround\s|\babout\s)?"
RANGE_END = r"(?:\s?(?:–|—|-|to)\s?(?P<y2>\d{1,4}))?"

# (name, regex, kind). Tried in order; overlapping later matches lose.
_PATTERNS: list[tuple[str, re.Pattern]] = [(n, re.compile(p, re.IGNORECASE)) for n, p in [
    ("h_dmy", APPROX + DAY + r"\s+(?:of\s+)?" + H_MONTH + r",?\s+" + YEAR + r"(?:\s*" + AH + r")?(?!\d)"),
    ("h_my", APPROX + H_MONTH + r",?\s+" + YEAR + r"\s*" + AH),
    ("h_y", APPROX + r"(?<![\d/])" + YEAR + RANGE_END + r"\s*" + AH),
    ("iso", r"(?<!\d)(?P<y>\d{4})-(?P<m>[01]\d)-(?P<d>[0-3]\d)(?!\d)"),
    ("w_dmy", APPROX + DAY + r"\s+(?:of\s+)?" + W_MONTH + r",?\s+" + YEAR + r"(?:\s*" + ERA + r")?(?![\d])"),
    ("w_mdy", APPROX + W_MONTH + r"\s+" + DAY + r",\s+" + YEAR + r"(?:\s*" + ERA + r")?(?!\d)"),
    ("w_my", APPROX + W_MONTH + r"\s+" + YEAR + r"(?:\s*" + ERA + r")?(?![\d:])"),
    ("w_y_era", APPROX + r"(?<![\d/])" + YEAR + RANGE_END + r"\s*" + ERA + r"(?![a-z])"),
    ("w_y_approx", r"(?P<approx>\bc\.\s?|\bca\.\s?|\bcirca\s)" + YEAR + RANGE_END + r"(?!\d)"),
    ("w_range", r"(?<![\d/-])(?P<y>1\d{3}|[2-9]\d{2})\s?[–—]\s?(?P<y2>\d{2,4})(?![\d])"),
    ("w_y_in", r"\b(?:in|of|since|from|during|until|by|year)\s+(?:the\s+year\s+)?(?P<y>1\d{3}|[2-9]\d{2}|20[0-2]\d)"
               + RANGE_END + r"(?![\d,.]\d)"),
]]


@dataclass
class DateMatch:
    start: int
    end: int
    raw: str
    calendar: str  # western | hijri
    year: int  # astronomical
    month: int | None
    day: int | None
    precision: str  # day | month | year | approximate
    kind: str
    year_end: int | None = None  # a range "1094–1101": its last year (astronomical)
    notes: list[str] = field(default_factory=list)


def normalize_digits(s: str) -> str:
    return s.translate(_DIGITS)


def _hijri_month(name: str) -> int | None:
    k = re.sub(r"[^a-z]", "", name.lower())
    if k in _HM:
        return _HM[k]
    k = re.sub(r"\s+", "", name)
    return _HM.get(k)


def _astro(display: int, bce: bool) -> int:
    return 1 - display if bce else display


def find_dates(text: str) -> list[DateMatch]:
    """All dates in text, longest-first, non-overlapping, in text order."""
    t = normalize_digits(text)
    found: list[DateMatch] = []
    taken: list[tuple[int, int]] = []
    for kind, pat in _PATTERNS:
        for m in pat.finditer(t):
            s, e = m.span()
            # Leading whitespace of APPROX-less patterns is not part of it.
            if any(s < te and e > ts for ts, te in taken):
                continue
            dm = _to_match(kind, m)
            if dm is None:
                continue
            found.append(dm)
            taken.append((s, e))
    found.sort(key=lambda d: d.start)
    return found


def _to_match(kind: str, m: re.Match) -> DateMatch | None:
    g = m.groupdict()
    approx = bool(g.get("approx"))
    y = int(g["y"])
    era = (g.get("era") or "").upper().replace(".", "").replace(" ", "")
    bce = era in ("BC", "BCE")
    month = day = None
    if kind.startswith("h_"):
        cal = "hijri"
        if g.get("hm"):
            month = _hijri_month(g["hm"])
            if month is None:
                return None
        if g.get("d"):
            day = int(g["d"])
    else:
        cal = "western"
        if g.get("wm"):
            month = WESTERN_MONTHS[g["wm"].lower().rstrip(".")]
        elif g.get("m"):
            month = int(g["m"])
        if g.get("d"):
            day = int(g["d"])
    if day is not None and not 1 <= day <= (30 if cal == "hijri" else 31):
        return None
    if month is not None and not 1 <= month <= 12:
        return None
    if y == 0 or y > 2100:
        return None
    if kind == "w_my" and month == 5 and not era and y < 100:
        return None  # "may 12" style false positives are handled by w_mdy; "May 5" is not a year
    year = _astro(y, bce)
    y2 = int(g["y2"]) if g.get("y2") else None
    notes = []
    if y2 is not None:
        if bce and y2 > y:
            return None
        if not bce and y2 < y:
            # "1094-95": abbreviated end year.
            if y2 < 100 and len(g["y2"]) <= 2:
                y2 = (y // 100) * 100 + y2
            if y2 < y:
                return None
        notes.append(f"range {g['y']}–{g['y2']}")
    precision = "approximate" if approx else ("day" if day else ("month" if month else "year"))
    if y2 is not None and precision == "day":
        precision = "year"
    return DateMatch(m.start(), m.end(), m.group(0).strip(), cal, year, month, day, precision, kind,
                     _astro(y2, bce) if y2 is not None else None, notes)


def parse_date_value(value, *, calendar_hint: str | None = None) -> DateMatch | None:
    """A spreadsheet cell: a date string, an ISO date, or a bare year."""
    if value is None:
        return None
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        y = int(value)
        if 1 <= y <= 2100 and float(value) == y:
            cal = calendar_hint or "western"
            return DateMatch(0, 0, str(y), cal, y, None, None, "year", "cell_year")
        return None
    s = normalize_digits(str(value)).strip()
    if not s:
        return None
    if re.fullmatch(r"-?\d{1,4}", s):
        y = int(s)
        if y == 0:
            return None
        cal = calendar_hint or "western"
        return DateMatch(0, len(s), s, cal, y if y > 0 else 1 + y, None, None, "year", "cell_year")
    m = re.fullmatch(r"(\d{1,4})\s*(BCE|BC|B\.C\.)", s, re.IGNORECASE)
    if m:
        return DateMatch(0, len(s), s, "western", 1 - int(m.group(1)), None, None, "year", "cell_year")
    if calendar_hint == "hijri" and not re.search(r"\b(AH|A\.H\.|H)\b|هـ", s):
        found = find_dates(s + " AH")
    else:
        found = find_dates(s)
    if not found:
        found = find_dates("in " + s)
    return max(found, key=lambda d: d.end - d.start) if found else None
