#!/usr/bin/env python3
"""Turn the Horizons "jadwal" export (phpMyAdmin .sql dump of jadwalmain,
jplaces, jsources, jlanguages) into Jadavil seed candidates, origin
`horizons`, all in the gated Fatimid section.

    python3 -I tools/horizons_import/import_horizons.py horizons_data.sql \
        --out candidates.jsonl --review review.csv [--upload]

Nothing is published: rows land in the admin seed queue to be checked.

What it does with each entry (see README.md):
- **Only book-sourced entries.** The English entries, the eye-witness
  accounts and reports with no book named are left out (counted in the
  stats): the editors do not consider them authentic.
- **Sources** are the bracketed codes in the text, not the `jsource`
  column (mostly "Don't know"): (ع) Uyun al-Akhbar, (م) Muntaza al-Akhbar,
  (ف) Iftitah al-Dawah, (ق) Kitab al-Manaqib wal-Mathalib, (رNN) the Risalah
  Ramadaniyya of 13NN AH by its title and author. Several codes = several
  sources. The codes and footnote marks ([xii]) leave the text; the original
  stays in each source's quote. No code: the row's `jsource` when the
  export marks it a book (`iskitaab`), named as its code would be.
- **Place**: the row's `jplace` (its country corrected where the export says
  India for Karbala, London, Nairobi...), else an Arabic place name from
  the export's own list found in the text (method `text`, lower confidence),
  else a general place: a region the text names (مصر، اليمن، المغرب...), else
  the region of the Dawat in that year (`ERAS`: Hijaz, Bilad al-Sham,
  Ifriqiya, Egypt, Yemen, India; method `era`, low confidence).
- **Date**: Hijri day/month/year as given; no day = month precision, no
  month = year precision; negative years are "N before the Hijra" as written
  (-53 = 53 BH). An impossible date (month 123, a year after 1450) keeps the
  row but sets `date_error`, so an editor fixes it before publishing.
- **Repeats**: the same text twice on the same date is kept once; the same
  text on other dates ("وقيل") is one event at the first date, with the
  others written into its details as "وقيل: ...".
- The export's `jaddedby` column (a member number) is never read.
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import html
import json
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path

HERE = Path(__file__).resolve().parent
TOOLS = HERE.parent
for p in (str(TOOLS), str(TOOLS / "wiki_seed"), str(TOOLS / "parser")):
    if p not in sys.path:
        sys.path.insert(0, p)

from jadavil_common import hijri as H  # noqa: E402
import location  # noqa: E402

ORIGIN = "horizons"
NO_PLACE = 266
YEAR_MAX = 1450
OPINION_YEAR_MAX = 974  # "وقيل" merges only in the old chronicles
TITLE_MAX = 160

# ---- the .sql dump --------------------------------------------------------------

_INSERT = re.compile(r"INSERT INTO `(\w+)` \(([^)]*)\) VALUES\s*", re.S)


def _values(s: str, i: int) -> tuple[list[list], int]:
    """Parse `(...), (...);` starting at s[i]; returns the tuples and the end."""
    rows: list[list] = []
    n = len(s)
    while i < n:
        while i < n and s[i] in " \t\r\n,":
            i += 1
        if i < n and s[i] == ";":
            return rows, i + 1
        if i >= n or s[i] != "(":
            raise ValueError(f"unexpected {s[i:i + 20]!r} at {i}")
        i += 1
        row: list = []
        while True:
            while s[i] in " \t\r\n":
                i += 1
            if s[i] == "'":
                i += 1
                buf = []
                while True:
                    c = s[i]
                    if c == "\\":
                        nxt = s[i + 1]
                        buf.append({"n": "\n", "r": "\r", "t": "\t", "0": "\0"}.get(nxt, nxt))
                        i += 2
                    elif c == "'" and s[i + 1] == "'":
                        buf.append("'")
                        i += 2
                    elif c == "'":
                        i += 1
                        break
                    else:
                        buf.append(c)
                        i += 1
                row.append("".join(buf))
            else:
                m = re.compile(r"[^,)\s]+").match(s, i)
                tok = m.group(0)
                i = m.end()
                row.append(None if tok.upper() == "NULL" else (int(tok) if re.fullmatch(r"-?\d+", tok) else tok))
            while s[i] in " \t\r\n":
                i += 1
            if s[i] == ",":
                i += 1
                continue
            if s[i] == ")":
                i += 1
                break
            raise ValueError(f"unexpected {s[i:i + 20]!r} at {i}")
        rows.append(row)
    return rows, i


def parse_dump(text: str) -> dict[str, list[dict]]:
    """Every INSERT in a phpMyAdmin dump, as {table: [row dict]}. Data only:
    nothing in the file is executed."""
    out: dict[str, list[dict]] = {}
    pos = 0
    while True:
        m = _INSERT.search(text, pos)
        if not m:
            return out
        cols = [c.strip().strip("`") for c in m.group(2).split(",")]
        rows, pos = _values(text, m.end())
        out.setdefault(m.group(1), []).extend(dict(zip(cols, r)) for r in rows)


# ---- sources ---------------------------------------------------------------------

BOOKS = {
    "ع": ("عيون الاخبار", "Uyun al-Akhbar", "Syedna Idris Imaduddin RA"),
    "م": ("منتزع الاخبار", "Muntaza al-Akhbar", "Syedi Qutbuddin QR"),
    "ف": ("افتتاح الدعوة", "Iftitah al-Dawah", "Syedna al-Qadi al-Noman RA"),
    "ق": ("كتاب المناقب والمثالب", "Kitab al-Manaqib wal-Mathalib", "Syedna al-Qadi al-Noman RA"),
}

_STS, _SMB, _SMS = "Syedna Taher Saifuddin RA", "Syedna Mohammed Burhanuddin RA", "Syedna Mufaddal Saifuddin TUS"

# Risalah Ramadaniyya by Hijri year (en.wikipedia.org/wiki/Risalah_Ramadaniyya).
RISALAH = {
    1335: ("ضوء نور الحق المبين", "Ḍawʾ nūr al-ḥaqq al-mubīn", _STS),
    1337: ("ثمرات علوم الهدى", "Thamarāt ʿulūm al-hudā", _STS),
    1338: ("زهر الرياض الازلية", "Zahr al-riyāḍ al-azaliyya", _STS),
    1339: ("درر البشارات", "Durar al-bishārāt", _STS),
    1340: ("المشرب الكوثري", "Al-Mashrab al-kawtharī", _STS),
    1341: ("درر الهدى المضيئة", "Durar al-hudā al-muḍīʾa", _STS),
    1342: ("روض عالم القدس", "Rawḍ ʿālam al-quds", _STS),
    1343: ("غرفة جنة", "Ghurfat Janna", _STS),
    1344: ("غرة الحق", "Ghurrat al-ḥaqq", _STS),
    1345: ("ثمار جنات عدن طيبة", "Thimār Jannāt ʿadnin ṭayyiba", _STS),
    1346: ("قطف شجرة خلدية", "Qaṭf shajara khuldiyya", _STS),
    1347: ("زبدة برهان الصدق الواضح", "Zubdat burhān al-ṣidq al-wāḍiḥ", _STS),
    1348: ("صبغ نور", "Ṣibgh nūr", _STS),
    1349: ("غرس الجنة", "Ghars al-janna", _STS),
    1350: ("درر اسرار آل الكرار", "Durar asrār āl al-Karrār", _STS),
    1351: ("نور روض الجنة", "Nūr rawḍ al-janna", _STS),
    1352: ("بحر فضل كبير", "Baḥr faḍl kabīr", _STS),
    1353: ("مسرات الفتح المبين", "Masarrat al-fatḥ al-mubīn", _STS),
    1354: ("الباب حظيرة القدس", "Al-Bāb ḥaẓīrat al-quds", _STS),
    1355: ("كرامة العقول الوضية", "Karāmat al-ʿuqūl al-waḍiyya", _STS),
    1356: ("صفحة عرفات المعارف", "Ṣafḥat ʿarafāt al-maʿārif", _STS),
    1357: ("انهار رياض الجنة", "Anhār riyāḍ al-janna", _STS),
    1358: ("سحب بركات الخلد", "Suḥub barakāt al-khuld", _STS),
    1359: ("ذات البركة", "Dhāt al-baraka", _STS),
    1360: ("كوثر خلد", "Kawthar khuld", _STS),
    1361: ("روضة فردوس", "Rawḍat firdaws", _STS),
    1362: ("دلو غدير حق", "Dalw Ghadīr ḥaqq", _STS),
    1363: ("مشربة تسنيم نور", "Mashrabat tasnīm nūr", _STS),
    1364: ("سلسبيل حكم غدق", "Salsabīl ḥikam ghadaq", _STS),
    1365: ("سرر رشد مرفوعة", "Surar rushd marfūʿa", _STS),
    1366: ("صور حوض مورود", "Ṣuwar ḥawḍ mawrūd", _STS),
    1367: ("تكبير سكينة فتح مبين", "Takbīr sakīnat fatḥ mubīn", _STS),
    1368: ("فلسفة فوز عظيم", "Falsafat fawz ʿaẓīm", _STS),
    1369: ("تذكرة لبيب", "Tadhkirat labīb", _STS),
    1370: ("سلسلة نعمة عظمى", "Silsilat niʿma ʿuẓmā", _STS),
    1371: ("نعم الصبغة الالهية", "Niʿam al-ṣibgha al-ilāhiyya", _STS),
    1372: ("خزائن امام المتقين", "Khazāʾin imām al-muttaqīn", _STS),
    1373: ("مفاتيح الياقوتة الحمراء", "Mafātīḥ al-yāqūta al-ḥamrāʾ", _STS),
    1374: ("نهر النور الشعشعاني", "Nahr al-nūr al-shaʿshaʿānī", _STS),
    1375: ("بلاغ الدعاة الفاطميين", "Balāgh al-duʿāt al-Fāṭimiyyīn", _STS),
    1376: ("اشعة الفيض الازلي", "Ashiʿʿat al-fayḍ al-azalī", _STS),
    1377: ("امثال سدرة المنتهى", "Amthāl sidrat al-muntahā", _STS),
    1378: ("روضة دار السلام", "Rawḍat dār al-salām", _STS),
    1379: ("توحيد الملة البيضاء", "Tawḥīd al-milla al-bayḍāʾ", _STS),
    1380: ("بركات اصحاب التطهير", "Barakāt aṣḥāb al-taṭhīr", _STS),
    1381: ("كمال النعم السابغة", "Kamāl al-niʿam al-sābigha", _STS),
    1382: ("تسبيح ذهب القدس", "Tasbīḥ dhahab al-quds", _STS),
    1383: ("شموس بركات الربانيين", "Shumūs barakāt al-rabbāniyyīn", _STS),
    1384: ("انهار فيوض الفاطميين", "Anhār fuyūḍ al-Fāṭimiyyīn", _STS),
    1385: ("استفتاح زبد المعارف", "Istiftāḥ zubad al-maʿārif", _SMB),
    1386: ("فيوضات الجنة", "Fuyūḍāt al-janna", _SMB),
    1387: ("سلام نضرة النعيم", "Salām naḍrat al-naʿīm", _SMB),
    1388: ("ذات النور", "Dhāt al-nūr", _SMB),
    1389: ("ظهور مجد الفاطميين", "Ẓuhūr majd al-Fāṭimiyyīn", _SMB),
    1390: ("بركة صبغة الله", "Barakat ṣibghat Allāh", _SMB),
    1391: ("نشر الخير", "Nashr al-khayr", _SMB),
    1392: ("ندى الفيوضات", "Nadā al-fuyūḍāt", _SMB),
    1393: ("سلسبيل روض القدس", "Salsabīl rawḍ al-quds", _SMB),
    1394: ("بركات دعاة الستر", "Barakāt duʿāt al-satr", _SMB),
    1435: ("حكمة الغيبة القدسانية الابدية", "Ḥikmat al-ghayba al-qudsāniyya al-abadiyya", _SMS),
    1436: ("شكر نعم اصحاب البركات", "Shukr niʿam aṣḥāb al-barakāt", _SMS),
    1437: ("جامعة ثمرات العلوم", "Jāmiʿat thamarāt al-ʿulūm", _SMS),
    1438: ("فيوضات يمنية طيبة", "Fuyūḍāt Yamaniyya ṭayyiba", _SMS),
    1439: ("ملتقى سفينة البركات", "Multaqā safīnat al-barakāt", _SMS),
    1440: ("دفينة مفاخر آل النبي الطهر", "Dafīnat mafākhir āl al-Nabī al-ṭuhr", _SMS),
}

# The export's source table, for entries whose text names no code.
SOURCE_CODES = {2: "ع", 3: "م", 4: "ق", 6: "ف", 7: "ر1440"}

# The Dai al-Mutlaq on a Hijri date: (until y, m, d inclusive, name). Each
# hands over on the day his predecessor passed away.
DUAT = [
    ((1333, 3, 10), "Syedna Abdullah Badruddin RA"),
    ((1385, 7, 19), "Syedna Taher Saifuddin RA"),
    ((1435, 3, 16), "Syedna Mohammed Burhanuddin RA"),
    ((99999, 12, 30), "Syedna Mufaddal Saifuddin TUS"),
]


def dai_on(year: int, month: int = 0, day: int = 0) -> str:
    """The Dai on that date; a date with no month counts as the year's end."""
    key = (year, month or 13, day or 31)
    for until, name in DUAT:
        if key <= until:
            return name
    return DUAT[-1][1]


# Sources an editor typed in full in the sheet's codes column.
FULL_NAMES = {"عيون الاخبار": "ع", "منتزع الاخبار": "م", "افتتاح الدعوة": "ف", "كتاب المناقب والمثالب": "ق",
              "دفينة مفاخر آل النبي الطهر 1440": "ر1440", "دفينة مفاخر ال النبي الطهر 1440": "ر1440"}
YEARLY = {"طرس": "Tirs", "الاقتباسات النورانية": "Al-Iqtibasat al-Nuraniyya"}


def source_of(token: str, year: int = 0, month: int = 0, day: int = 0) -> dict | None:
    """A code (ع, ر77...), a full book name, or a yearly title ("طرس 1333")."""
    t = " ".join(token.replace("\u00a0", " ").split())
    t = FULL_NAMES.get(t, t)
    m = re.fullmatch(r"(" + "|".join(YEARLY) + r")\s*(\d{4})", t)
    if m:
        y = int(m.group(2))
        when = (y, month, day) if y == year else (y, 0, 0)
        return {"kind": "book", "title": f"{m.group(1)} {y}", "work": f"{YEARLY[m.group(1)]} {y} AH",
                "author": dai_on(*when)}
    return source_for(t.replace(" ", ""))


def cell_codes(cell: str) -> list[str]:
    """The sheet's codes column: tokens split on commas (Arabic or Latin)."""
    out = []
    for tok in re.split(r"\s*[،,]\s*", (cell or "").strip()):
        tok = " ".join(tok.replace("\u00a0", " ").split())
        if tok and tok not in out:
            out.append(tok)
    return out


_CODE = r"(?:[عمفق]|ر\s?\d{2,4})"
_SEP = r"[\s,،\u00a0]*"
# A bracket holding only source codes: (ع) (ع، م) (م، ر77) (ر44، م).
_CODES = re.compile(r"\(\s*" + _CODE + r"(?:" + _SEP + _CODE + r")*" + r"\s*\)")
# A bracket that ends with codes after other words: (في فخ ،ع).
_TAIL = re.compile(r"\(([^()]*?)[\s,،\u00a0]+(" + _CODE + r"(?:" + _SEP + _CODE + r")*)\s*\)")
_FOOTNOTE = re.compile(r"\[\s*[ivxlcdm\d]+\s*\]", re.I)


def _codes(s: str) -> list[str]:
    return [c.replace(" ", "") for c in re.findall(_CODE, s)]


def source_for(code: str) -> dict | None:
    if code in BOOKS:
        ar, en, author = BOOKS[code]
        return {"kind": "book", "title": ar, "work": en, "author": author}
    m = re.fullmatch(r"ر(\d{2,4})", code)
    if m:
        n = int(m.group(1))
        year = n if n > 1000 else 1300 + n
        if year in RISALAH:
            ar, en, author = RISALAH[year]
            return {"kind": "book", "title": ar, "work": f"Risalah Ramadaniyya {year} AH: {en}", "author": author}
        return {"kind": "book", "title": f"رسالة رمضانية {year}", "work": f"Risalah Ramadaniyya {year} AH",
                "author": None}
    return None


def split_sources(text: str) -> tuple[str, list[str]]:
    """The text without its source codes and footnote marks, and the codes in order."""
    codes: list[str] = []

    def take(m: re.Match) -> str:
        codes.extend(_codes(m.group(0)))
        return " "

    t = _CODES.sub(take, text)

    def tail(m: re.Match) -> str:
        codes.extend(_codes(m.group(2)))
        return f"({m.group(1).strip()})"

    t = _TAIL.sub(tail, t)
    t = _FOOTNOTE.sub(" ", t)
    t = re.sub(r"\s+([،,.؛)])", r"\1", re.sub(r"[\s\u00a0]+", " ", t)).strip(" ،,")
    seen: list[str] = []
    for c in codes:
        if c not in seen:
            seen.append(c)
    return t, seen


# ---- places ----------------------------------------------------------------------

# The export's country column is often "India" by default. id -> (name, country).
PLACE_FIX = {
    3: ("Uhud", "Saudi Arabia"), 4: ("Ahmedabad", "India"), 12: ("United Arab Emirates", "United Arab Emirates"),
    13: ("Hudaybiyyah", "Saudi Arabia"), 14: ("Hutaib", "Yemen"), 17: ("Syria", "Syria"), 18: ("Taif", "Saudi Arabia"),
    19: ("Madina Munawwara", "Saudi Arabia"), 21: ("Makkah Mukarramah", "Saudi Arabia"), 22: ("Mahdia", "Tunisia"),
    23: ("Najaf", "Iraq"), 24: ("Nukhayla", "Iraq"), 25: ("Yamamah", "Saudi Arabia"), 29: ("Amsterdam", "Netherlands"),
    34: ("Australia", "Australia"), 40: ("Badr", "Saudi Arabia"), 48: ("Bustan Bani Amir", "Saudi Arabia"),
    49: ("Bosra", "Syria"), 50: ("Baghdad", "Iraq"), 54: ("Banu Mustaliq", "Saudi Arabia"),
    55: ("Banu Nadir", "Saudi Arabia"), 56: ("Banu Qurayza", "Saudi Arabia"), 57: ("Banu Lahyan", "Saudi Arabia"),
    58: ("Bani Murra", "Yemen"), 70: ("Bait al-Muqaddas (Jerusalem)", None), 72: ("Beirut", "Lebanon"),
    97: ("Tanga", "Tanzania"), 98: ("Tabuk", "Saudi Arabia"), 99: ("Turkey", "Turkey"), 102: ("Tunisia", "Tunisia"),
    107: ("Jabal Thawr", "Saudi Arabia"), 109: ("Germany", "Germany"), 110: ("Algeria", "Algeria"),
    123: ("Hunayn", "Saudi Arabia"), 128: ("Khaybar", "Saudi Arabia"), 130: ("Dar es Salaam", "Tanzania"),
    132: ("Dubai", "United Arab Emirates"), 134: ("Damascus", "Syria"), 148: ("Dumat al-Jandal", "Saudi Arabia"),
    154: ("Dhat al-Riqa", "Saudi Arabia"), 170: ("Rum (Byzantium)", None), 172: ("Zambia", "Zambia"),
    173: ("Zabid", "Yemen"), 180: ("Sbeitla", "Tunisia"), 183: ("Salamiyah", "Syria"), 186: ("Singapore", "Singapore"),
    189: ("Surat", "India"), 194: ("Sharjah", "United Arab Emirates"), 195: ("Shibam", "Yemen"),
    198: ("Siffin", "Syria"), 199: ("Sanaa", "Yemen"), 201: ("Arafat", "Saudi Arabia"),
    204: ("Ghadir Khumm", "Saudi Arabia"), 206: ("Persia", "Iran"), 208: ("Kairouan", "Tunisia"),
    214: ("Karbala", "Iraq"), 238: ("Kufa", "Iraq"), 246: ("Galiakot", "India"), 252: ("London", "United Kingdom"),
    256: ("Libya", "Libya"), 258: ("Mu'tah", "Jordan"), 262: ("Mada'in (Ctesiphon)", "Iraq"),
    274: ("Mumbai", "India"), 275: ("Mombasa", "Kenya"), 280: ("Mina", "Saudi Arabia"),
    286: ("Morogoro", "Tanzania"), 294: ("Nukhayla", "Iraq"), 300: ("Nairobi", "Kenya"),
    302: ("Halvad & Morbi", "India"), 303: ("India", "India"), 317: ("Sanaa", "Yemen"), 319: ("Jodiya", "India"),
}
# Region for the two places without a country.
_REGION_FIX = {70: "Asia", 170: "Europe"}

# Arabic names that are also ordinary words or parts of names ("بدر الدين",
# "أحد" = one): found in a text only right after a preposition.
_NEEDS_PREP = {"بدر", "احد", "فارس", "منى", "حنين", "روم", "عرفة", "مدائن", "تبوك", "خيبر", "يمن"}
_PREP = r"(?:الي|في|من|عن|نحو|قرب|ب|ل)\s*"  # normalised (ى→ي, إ→ا), like the text
# One word of a longer place name that the texts use alone. A checked list:
# deriving them finds "سلام" (Dar es Salaam) in every "عليه السلام".
_ONE_WORD = {"كربلاء", "قاهره", "معزيه", "مهديه", "شارقه", "حطيب", "جندل", "رقاع", "قريظه", "لحيان", "مصطلق", "نضير"}


@dataclass
class Place:
    id: int
    name_ar: str
    name: str
    country: str | None
    region: str | None
    is_country: bool = False

    def payload(self, confidence: float, method: str) -> dict:
        return {"name": self.name, "name_ar": self.name_ar or None, "area": None, "country": self.country,
                "region": self.region, "lat": None, "lng": None,
                "precision": "country" if self.is_country else "city",
                "confidence": confidence, "method": method}


def build_places(rows: list[dict]) -> dict[int, Place]:
    out: dict[int, Place] = {}
    for r in rows:
        pid = int(r["id"])
        if pid == NO_PLACE:
            continue
        en = html.unescape(str(r.get("place") or "")).strip()
        if pid in PLACE_FIX:
            name, country = PLACE_FIX[pid]
        elif "," in en:
            name, country = [x.strip() for x in en.rsplit(",", 1)]
        else:
            name, country = en, None
        name = " ".join(name.split()).title() if name.isupper() or name.islower() else " ".join(name.split())
        rec = location.country_record(country) if country else None
        canonical = (rec.get("parent") or rec["name"]) if rec else country
        region = location._continent(rec) if rec else _REGION_FIX.get(pid)
        is_country = rec is not None and name.lower() == (country or "").lower()
        out[pid] = Place(pid, str(r.get("makan") or "").strip(), name, canonical, region, is_country)
    return out


def _norm_ar(s: str) -> str:
    s = re.sub(r"[\u064b-\u0652\u0640]", "", s)  # harakat, tatweel
    return s.replace("أ", "ا").replace("إ", "ا").replace("آ", "ا").replace("ة", "ه").replace("ى", "ي")


class PlaceFinder:
    """Arabic place names of the export, found in a text with their attached
    letters (بدمشق، الى بغداد، والمدينة) but never inside a longer word."""

    def __init__(self, places: dict[int, Place]):
        self.items = []
        # One word of a longer name ("كربلاء" of "كربلاء المعلى"), from _ONE_WORD,
        # unless two places share it.
        words: dict[str, set[int]] = {}
        for p in places.values():
            parts = _norm_ar(p.name_ar).split()
            if len(parts) > 1:
                for w in parts:
                    w = re.sub(r"^ال", "", w)
                    if w in _ONE_WORD:
                        words.setdefault(w, set()).add(p.id)
        extra = {next(iter(ids)): [w for w, i in words.items() if i == ids] for w, ids in words.items() if len(ids) == 1}
        for p in places.values():
            for n in {p.name_ar, re.sub(r"^ال", "", p.name_ar), *extra.get(p.id, [])}:
                n = _norm_ar(n.strip())
                if len(n) < 3:
                    continue
                prefix = _PREP if n in _NEEDS_PREP else r"(?:و|ف)?(?:ب|ل|ك)?(?:ال)?"
                pat = re.compile(r"(?:^|(?<=[\s(،,.]))" + prefix + re.escape(n) + r"(?=$|[\s.,،؛)\]:])")
                self.items.append((len(n), n, pat, p))
        self.items.sort(key=lambda x: -x[0])

    def find(self, text: str) -> list[Place]:
        t = _norm_ar(text)
        hits: list[tuple[int, int, Place]] = []
        for _, n, pat, p in self.items:
            for m in pat.finditer(t):
                if n == "بدر" and t[m.end():].lstrip().startswith("الدين"):
                    continue
                if any(m.start() < e and s < m.end() for s, e, _ in hits):
                    continue
                hits.append((m.start(), m.end(), p))
        found: list[Place] = []
        for _, _, p in sorted(hits, key=lambda h: h[0]):  # reading order
            if p not in found:
                found.append(p)
        return found


# ---- a general place when none is named ----------------------------------------

# (name, country, region, precision). Regions the texts name, and the region
# where the Dawat was in each period, for entries that name no place.
_HIJAZ = ("Hijaz", "Saudi Arabia", "Asia", "region")
_SHAM = ("Bilad al-Sham", "Syria", "Asia", "region")
_IFRIQIYA = ("Ifriqiya", "Tunisia", "Africa", "region")
_EGYPT = ("Egypt", "Egypt", "Africa", "country")
_YEMEN = ("Yemen", "Yemen", "Asia", "country")
_INDIA = ("India", "India", "Asia", "country")
REGION_WORDS = [  # normalised; هند (a name), سند (a chain of narration), فارس (a rider) left out
    ("مصر", _EGYPT), ("اليمن", _YEMEN), ("الهند", _INDIA), ("الحجاز", _HIJAZ), ("الشام", _SHAM),
    ("افريقيه", _IFRIQIYA), ("العراق", ("Iraq", "Iraq", "Asia", "country")),
    ("المغرب", ("Maghrib", None, "Africa", "region")),
]
ERAS = [(148, _HIJAZ), (296, _SHAM), (361, _IFRIQIYA), (526, _EGYPT), (974, _YEMEN), (99999, _INDIA)]
_REGION_PATS = [(re.compile(r"(?:^|(?<=[\s(،,.]))(?:و|ف)?(?:ب|ل|ك)?" + re.escape(w) + r"(?=$|[\s.,،؛)\]:])"), v)
                for w, v in REGION_WORDS]


def _general(v: tuple, confidence: float, method: str) -> dict:
    name, country, region, precision = v
    return {"name": name, "name_ar": None, "area": None, "country": country, "region": region,
            "lat": None, "lng": None, "precision": precision, "confidence": confidence, "method": method}


def general_place(text: str, year: int) -> dict:
    """The region the text names, else the Dawat's region in that year."""
    t = _norm_ar(text)
    for pat, v in _REGION_PATS:
        if pat.search(t):
            return _general(v, 0.5, "text_region")
    for last, v in ERAS:
        if year <= last:
            return _general(v, 0.3, "era")
    raise AssertionError("unreachable")


# ---- dates, kinds, rows -----------------------------------------------------------

HIJRI_MONTHS_AR = ["محرم", "صفر", "ربيع الاول", "ربيع الآخر", "جمادى الاولى", "جمادى الآخرة",
                   "رجب", "شعبان", "رمضان", "شوال", "ذو القعدة", "ذو الحجة"]


def hijri_year(y: int) -> int:
    """The export writes years before the Hijra as negative numbers (-53 =
    53 BH); Jadavil counts them astronomically (0 = 1 BH, -52 = 53 BH)."""
    return y + 1 if y < 0 else y


def date_of(day: int, month: int, year: int) -> tuple[dict, str | None]:
    precision = "day" if day and month else ("month" if month else "year")
    y = hijri_year(year)
    m, d = month or 1, day or 1
    base = {"calendar_origin": "hijri", "month": m, "day": d, "precision": precision, "recurring": False}
    if year == 0:
        return base, "year 0 is not a Hijri year"
    if year > YEAR_MAX:
        return base, f"year {year} looks wrong (after {YEAR_MAX} AH)"
    if not 1 <= m <= 12:
        return {**base, "month": 1}, f"month {month} is not a Hijri month"
    if d > H.hijri_month_length(y, m):
        return {**base, "day": min(d, 30)}, f"day {day} is not in that month"
    jdn = H.hijri_to_jdn(y, m, d)
    w = H.jdn_to_western(jdn)
    h = H.jdn_to_hijri(jdn)
    return {**base, "year": w.year, "display_year": H.astronomical_to_historical(w.year), "month": w.month,
            "day": w.day, "jdn": jdn, "western": {"y": w.year, "m": w.month, "d": w.day},
            "hijri": {"y": h.year, "m": h.month, "d": h.day}}, None


def say_date(day: int, month: int, year: int) -> str:
    y = f"{-year} قبل الهجرة" if year < 0 else f"{year} هـ"
    if month and 1 <= month <= 12:
        return (f"{day} " if day else "") + f"{HIJRI_MONTHS_AR[month - 1]} {y}"
    return y


_BIRTH = re.compile(r"(?:^|[\s(])(?:و)?(?:ولادة|ميلاد|ولد|وُلد|مولد)|\bborn\b|\bbirth\b|milad", re.I)
_DEATH = re.compile(r"(?:^|[\s(])(?:و|ف)?(?:وفاة|توفي|توفى|مات|قتل|استشهد|شهادة|ارتحل الى دار الخلد|نقل الى رحمة)"
                    r"|\bdied\b|\bdeath\b|\bwafat\b|\bmartyr", re.I)


def category_of(text: str) -> str:
    head = text[:80]
    if _BIRTH.search(head):
        return "birth"
    if _DEATH.search(head):
        return "death"
    return "event"


def make_title(text: str) -> str:
    t = text.strip()
    if len(t) <= TITLE_MAX:
        return t
    cut = t[:TITLE_MAX].rsplit(" ", 1)[0]
    return cut.rstrip("،,;:") + "…"


@dataclass
class Entry:
    id: int
    day: int
    month: int
    year: int
    text: str
    raw: str
    place_id: int
    source_id: int
    lang: str
    codes: list[str] = field(default_factory=list)
    english: str | None = None  # the English original of a translated entry


def entries(tables: dict[str, list[dict]]) -> list[Entry]:
    langs = {int(r["id"]): str(r.get("language") or "") for r in tables.get("jlanguages", [])}
    out = []
    for r in tables.get("jadwalmain", []):
        raw = html.unescape(str(r.get("akhbar") or "")).strip()
        if not raw:
            continue
        text, codes = split_sources(raw)
        lname = langs.get(int(r.get("language") or 0), "")
        lang = "en" if lname == "English" else ("lsd" if "الدعوة" in lname or lname == "Lisanish" else "ar")
        out.append(Entry(int(r["id"]), int(r.get("jdate") or 0), int(r.get("jmonth") or 0), int(r.get("jyear") or 0),
                         text, raw, int(r.get("jplace") or NO_PLACE), int(r.get("jsource") or 1), lang, codes))
    out.sort(key=lambda e: e.id)
    # A row that is only codes ("(ع، م، ر44)") is the source line of the row
    # before it, split off in the export.
    kept: list[Entry] = []
    for e in out:
        if not e.text.strip(" .،,()"):
            if kept and e.codes:
                prev = kept[-1]
                prev.codes += [c for c in e.codes if c not in prev.codes]
                prev.raw += " " + e.raw
            continue
        kept.append(e)
    return kept


@dataclass
class SheetRow:
    day: int
    month: int
    year: int
    text: str
    codes: list[str]


def _num(v) -> int:
    if v is None or (isinstance(v, str) and not v.strip()):
        return 0
    return int(float(v))


def read_sheet(path: Path) -> dict[int, SheetRow]:
    """The review sheet (`horizons_all_rows.csv`, perhaps saved as .xlsx) as
    an editor corrected it: id, hijri day, month, year, text, codes in text."""
    import readers  # tools/parser
    tables = readers.read_xlsx(path) if path.suffix.lower() == ".xlsx" else readers.read_csv(path)
    t = tables[0]
    col = {h: i for i, h in enumerate(t.headers)}
    need = ["id", "hijri day", "month", "year", "text", "codes in text"]
    missing = [h for h in need if h not in col]
    if missing:
        raise SystemExit(f"{path}: missing columns {missing}")
    out = {}
    for r in t.rows:
        if r[col["id"]] in (None, ""):
            continue
        out[_num(r[col["id"]])] = SheetRow(_num(r[col["hijri day"]]), _num(r[col["month"]]), _num(r[col["year"]]),
                                           str(r[col["text"]] or "").strip(), cell_codes(str(r[col["codes in text"]] or "")))
    return out


# English entries the editors kept, translated to Arabic.
ASHARA_CITIES = {
    "calcutta": "كلكته", "kolkata": "كلكته", "chennai": "مدراس", "colombo": "كولمبو", "dahod": "دوحد",
    "dar es salaam": "دار السلام", "dubai": "دبي", "houston": "هيوستن", "indore": "اندور", "jamnagar": "جامنگر",
    "kapadvanj": "كپرونج", "karachi": "كراچي", "khambat": "كهمبات", "marol": "مرول",
    "mecca & medina": "المكة المكرمة والمدينة المنورة", "medina": "المدينة المنورة", "misr": "مصر",
    "mombasa": "ممباسا", "mumbai": "ممبئي", "mumbai & kapadvanj": "ممبئي وكپرونج", "nairobi": "نيروبي",
    "pune": "پونه", "rampura": "رامپورا", "sidhpur": "سيدهپور", "surat": "سورت", "surat & mumbai": "سورت وممبئي",
    "udaipur": "اديپور", "zalra patan": "جهالرا پاطن",
}


def translate_english(text: str) -> str | None:
    """"Ashara Mubaraka held at <city>" → "انعقدت العشرة المباركة في <city>";
    None for anything else (left out, counted)."""
    m = re.fullmatch(r"Ashara Mubaraka held at\s*(.*?)\s*\.?", " ".join(text.split()), re.I)
    if not m:
        return None
    city = m.group(1).strip().lower()
    if city in ("", "-"):
        return "انعقدت العشرة المباركة"
    ar = ASHARA_CITIES.get(city)
    return f"انعقدت العشرة المباركة في {ar}" if ar else None


def _key(text: str) -> str:
    return re.sub(r"[\W_]+", "", _norm_ar(text.lower()))


def build_rows(tables: dict[str, list[dict]], sheet: dict[int, "SheetRow"] | None = None) -> tuple[list[dict], dict]:
    """Rows for the seed queue. With `sheet` (the editors' corrected review
    sheet, `read_sheet`), only its entries come in, with its codes, date and
    text, and each needs a source; the English ones are translated."""
    places = build_places(tables.get("jplaces", []))
    finder = PlaceFinder(places)
    own_sources = {int(r["id"]): r for r in tables.get("jsources", [])}
    stats = {"entries": 0, "skipped_english": 0, "skipped_witness": 0, "skipped_no_book": 0,
             "rows": 0, "repeats_dropped": 0, "merged_other_dates": 0, "place_from_row": 0,
             "place_from_text": 0, "place_general": 0, "date_errors": 0,
             "not_in_sheet": 0, "translated": 0, "skipped_untranslated": 0, "skipped_unknown_source": 0,
             "unknown_sources": {},
             "by_source": {}, "by_category": {}, "by_precision": {}}
    groups: dict[str, list[Entry]] = {}
    for e in entries(tables):
        stats["entries"] += 1
        own = own_sources.get(e.source_id)
        if sheet is not None:
            row = sheet.get(e.id)
            if row is None:
                stats["not_in_sheet"] += 1
                continue
            e.day, e.month, e.year = row.day, row.month, row.year
            if " ".join(row.text.split()) != " ".join(e.raw.split()):
                e.raw = row.text
                e.text, text_codes = split_sources(row.text)
                e.codes += [c for c in text_codes if c not in e.codes]
            e.codes += [c for c in row.codes if c not in e.codes]
            if e.lang == "en":
                ar = translate_english(e.text)
                if ar is None:
                    stats["skipped_untranslated"] += 1
                    continue
                e.english, e.text, e.lang = e.text, ar, "ar"
                stats["translated"] += 1
            if not e.codes:
                stats["skipped_no_book"] += 1
            else:
                groups.setdefault(_key(e.text), []).append(e)
            continue
        if not e.codes and own is not None and int(own.get("iskitaab") or 0):
            e.codes = [SOURCE_CODES.get(e.source_id) or f"src{e.source_id}"]
        # Only what a book says goes in: not the English diary lines, not
        # eye-witness accounts, not reports with no book named.
        if e.lang == "en":
            stats["skipped_english"] += 1
        elif not e.codes and own is not None and str(own.get("name") or "").lower().startswith("eye witness"):
            stats["skipped_witness"] += 1
        elif not e.codes:
            stats["skipped_no_book"] += 1
        else:
            groups.setdefault(_key(e.text), []).append(e)

    rows = []
    clusters: list[list[Entry]] = []
    for es in groups.values():
        mine: list[list[Entry]] = []
        seen: set = set()
        for e in es:
            if (e.day, e.month, e.year) in seen:
                stats["repeats_dropped"] += 1
                continue
            seen.add((e.day, e.month, e.year))
            # Another date of the same Arabic report a year or less away, in
            # the old chronicles (to 974 AH), is a second opinion ("وقيل").
            # Later the same line is a yearly event (the Ashara, a journey)
            # or a diary entry, and so is anything first written in English.
            for c in mine:
                if (e.lang != "en" and c[0].lang != "en" and not e.english and not c[0].english
                        and max(e.year, c[0].year) <= OPINION_YEAR_MAX and abs(e.year - c[0].year) <= 1):
                    c.append(e)
                    break
            else:
                mine.append([e])
        clusters += mine
    for first, *others in clusters:
        stats["merged_other_dates"] += len(others)

        codes: list[str] = []
        for e in [first, *others]:
            codes += [c for c in e.codes if c not in codes]
        notes: list[str] = []
        sources = []
        for c in codes:
            if re.fullmatch(r"src\d+", c):  # a book of the source table with no code of its own
                own = own_sources[int(c[3:])]
                s = {"kind": "book", "title": str(own.get("ism") or ""), "work": str(own.get("name") or ""),
                     "author": str(own.get("author") or "") or None}
            else:
                s = source_of(c, first.year, first.month, first.day)
            if s is None:
                stats["unknown_sources"][c] = stats["unknown_sources"].get(c, 0) + 1
                continue
            m = re.search(r"(\d{4})$", s["title"])
            if m and s["work"].startswith(tuple(YEARLY.values())) and int(m.group(1)) != first.year:
                notes.append(f"source year {m.group(1)} differs from the entry's year {first.year}")
            if all((x["title"], x["work"]) != (s["title"], s["work"]) for x in sources):  # (ع) and عيون الاخبار
                sources.append({**s, "quote": first.raw[:500]})
        if not sources:
            stats["skipped_unknown_source"] += 1
            continue
        if first.english:
            notes.append("translated from the English: " + first.english)
        for s in sources:
            stats["by_source"][s["work"] if s.get("work") else s["title"]] = \
                stats["by_source"].get(s["work"] if s.get("work") else s["title"], 0) + 1

        place = None
        if first.place_id in places:
            place = places[first.place_id].payload(0.9, "horizons_place")
            stats["place_from_row"] += 1
        else:
            found = finder.find(first.text)
            if found:
                place = found[0].payload(0.6, "text")
                stats["place_from_text"] += 1
                if len(found) > 1:
                    notes.append("other places named: " + ", ".join(p.name for p in found[1:]))
            else:
                place = general_place(first.text, first.year)
                stats["place_general"] += 1
                notes.append(f"general place ({place['method']}): {place['name']}; name the city if known")

        date, err = date_of(first.day, first.month, first.year)
        if err:
            stats["date_errors"] += 1
        details = None
        if others:
            details = "وقيل: " + "؛ ".join(say_date(e.day, e.month, e.year) for e in others)
            notes.append(f"merged Horizons #{', #'.join(str(e.id) for e in others)} (same text, other dates)")
        category = category_of(first.text)
        stats["by_category"][category] = stats["by_category"].get(category, 0) + 1
        stats["by_precision"][date["precision"]] = stats["by_precision"].get(date["precision"], 0) + 1
        conf = 0.45 + (0.2 if place and place["method"] == "horizons_place" else (0.1 if place else 0)) \
            + (0.15 if codes else 0) + (0.1 if date["precision"] == "day" else 0)
        title = make_title(first.text)
        row = {
            "external_id": f"horizons:{first.id}",
            "origin": ORIGIN,
            "category": category,
            "section": "fatimid",
            "selected": False,
            "lang": first.lang,
            "title": title,
            "summary": first.text,
            "details": details,
            "date": date,
            "people": [],
            "place": place,
            "needs_location": place is None,
            "sources": sources,
            "pages": None,
            "wikitext_matched": False,
            "relevance_baseline": 0.5,
            "confidence": round(min(0.95, conf), 3),
            "notes": notes,
            "dedupe_key": f"{date.get('jdn', 'h%d-%d-%d' % (first.year, first.month, first.day))}:"
                          + hashlib.sha1(_key(first.text).encode()).hexdigest()[:16],
        }
        if err:
            row["date_error"] = err
        rows.append(row)
    stats["rows"] = len(rows)
    return rows, stats


def write_review(rows: list[dict], path: Path) -> None:
    with path.open("w", newline="", encoding="utf-8-sig") as f:
        w = csv.writer(f)
        w.writerow(["external_id", "hijri", "precision", "kind", "title", "place", "country", "place_method",
                    "sources", "date_error", "notes", "other dates"])
        for r in rows:
            d = r["date"]
            h = d.get("hijri") or {}
            p = r["place"] or {}
            w.writerow([r["external_id"], f"{h.get('d', '')}/{h.get('m', '')}/{h.get('y', '')}", d["precision"],
                        r["category"], r["title"], p.get("name_ar") or p.get("name") or "", p.get("country") or "",
                        p.get("method") or "", " + ".join(s.get("work") or s["title"] for s in r["sources"]),
                        r.get("date_error") or "", "; ".join(r["notes"]), r["details"] or ""])


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("dump", type=Path, help="the phpMyAdmin .sql export")
    ap.add_argument("--out", type=Path, help="candidates.jsonl")
    ap.add_argument("--review", type=Path, help="a CSV to check by eye")
    ap.add_argument("--upload", action="store_true", help="send the rows to the seed queue")
    ap.add_argument("--sheet", type=Path, help="the editors' corrected review sheet (.xlsx or .csv)")
    a = ap.parse_args(argv)
    rows, stats = build_rows(parse_dump(a.dump.read_text(encoding="utf-8")),
                             read_sheet(a.sheet) if a.sheet else None)
    if a.out:
        with a.out.open("w", encoding="utf-8") as f:
            for r in rows:
                f.write(json.dumps(r, ensure_ascii=False) + "\n")
    if a.review:
        write_review(rows, a.review)
    print(json.dumps(stats, ensure_ascii=False, indent=2))
    if a.upload:
        from upload import upload
        res = upload(rows, origin=ORIGIN)
        print("uploaded:", res)
    return 0


if __name__ == "__main__":
    sys.exit(main())
