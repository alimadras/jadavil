import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
TOOLS = HERE.parent.parent
for p in (str(HERE.parent), str(TOOLS), str(TOOLS / "wiki_seed")):
    if p not in sys.path:
        sys.path.insert(0, p)

import import_horizons as I  # noqa: E402
from jadavil_common import hijri as H  # noqa: E402

DUMP = (HERE / "sample_dump.sql").read_text(encoding="utf-8")


class ImportTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tables = I.parse_dump(DUMP)
        rows, cls.stats = I.build_rows(cls.tables)
        cls.rows = {r["external_id"]: r for r in rows}

    def test_dump_parses_quotes_and_escapes(self):
        self.assertEqual(len(self.tables["jadwalmain"]), 24)
        self.assertEqual(self.tables["jsources"][0]["name"], "Don't Know")
        self.assertEqual(self.rows["horizons:15"]["summary"], 'It\'s a "quoted" line\\with a backslash')

    def test_member_number_is_never_carried(self):
        self.assertNotIn("11111111", repr(self.rows))

    def test_codes_become_sources_and_leave_the_text(self):
        r = self.rows["horizons:4"]
        self.assertEqual(r["summary"], "وقعة بدر الكبرى")
        self.assertEqual([s["work"] for s in r["sources"]], ["Uyun al-Akhbar", "Muntaza al-Akhbar"])
        self.assertEqual(r["sources"][0]["author"], "Syedna Idris Imaduddin RA")
        self.assertIn("(ع، م)", r["sources"][0]["quote"], "the original stays as the quote")
        self.assertEqual(self.rows["horizons:6"]["summary"], "استشهاد الامام الحسين (في كربلاء)")
        self.assertEqual(self.rows["horizons:6"]["sources"][0]["work"], "Muntaza al-Akhbar")
        self.assertEqual(self.rows["horizons:7"]["summary"], "ومات عبد الملك بدمشق", "footnote mark dropped")
        self.assertEqual(self.rows["horizons:7"]["sources"][0]["work"], "Kitab al-Manaqib wal-Mathalib")
        self.assertEqual(self.rows["horizons:13"]["sources"][0]["work"], "Iftitah al-Dawah")

    def test_risalah_code_is_named(self):
        s = self.rows["horizons:8"]["sources"][0]
        self.assertEqual(s["title"], "امثال سدرة المنتهى")
        self.assertEqual(s["work"], "Risalah Ramadaniyya 1377 AH: Amthāl sidrat al-muntahā")
        self.assertEqual(s["author"], "Syedna Taher Saifuddin RA")
        self.assertIsNotNone(I.source_for("ر44"))  # a year without a page entry still gets a name

    def test_only_book_sources_come_in(self):
        for gone in ("horizons:9", "horizons:10", "horizons:14", "horizons:17"):
            self.assertNotIn(gone, self.rows)
        self.assertEqual((self.stats["skipped_english"], self.stats["skipped_witness"],
                          self.stats["skipped_no_book"]), (4, 2, 3))
        for r in self.rows.values():
            self.assertEqual({s["kind"] for s in r["sources"]}, {"book"})

    def test_codes_only_row_belongs_to_the_one_before(self):
        self.assertNotIn("horizons:19", self.rows)
        self.assertEqual([s["work"][:22] for s in self.rows["horizons:18"]["sources"]],
                         ["Uyun al-Akhbar", "Muntaza al-Akhbar", "Risalah Ramadaniyya 13"])

    def test_book_in_the_source_column(self):
        s = self.rows["horizons:12"]["sources"][0]
        self.assertEqual(s["work"], "Uyun al-Akhbar", "named as its code would be")
        s = self.rows["horizons:16"]["sources"][0]
        self.assertEqual(s["title"], "دفينة مفاخر آل النبي الطهر")
        self.assertEqual(s["author"], "Syedna Mufaddal Saifuddin TUS")

    def test_places(self):
        self.assertEqual(self.rows["horizons:4"]["place"]["name"], "Badr")
        self.assertEqual(self.rows["horizons:4"]["place"]["country"], "Saudi Arabia")
        p = self.rows["horizons:6"]["place"]
        self.assertEqual((p["name"], p["country"], p["region"], p["method"]), ("Karbala", "Iraq", "Asia", "text"))
        self.assertEqual(self.rows["horizons:7"]["place"]["name"], "Damascus", "بدمشق: attached ب")
        self.assertEqual(self.rows["horizons:5"]["place"]["name"], "Baghdad")
        self.assertEqual(self.rows["horizons:16"]["place"]["country"], "India")
        p = self.rows["horizons:13"]["place"]
        self.assertEqual((p["name"], p["country"], p["precision"], p["method"]),
                         ("Ifriqiya", "Tunisia", "region", "era"), "no place named: the Dawat's region in 300 AH")
        self.assertFalse(any(r["needs_location"] for r in self.rows.values()))
        self.assertEqual(I.general_place("دخل الداعي اليمن", 268)["name"], "Yemen", "a region in the text wins")
        self.assertEqual(I.general_place("ارسل الداعي الى بلد كتامة في المغرب", 279)["name"], "Maghrib")
        self.assertEqual(I.general_place("خبر عن هند بنت عتبة", 5)["name"], "Hijaz", "هند is a name")
        self.assertEqual([I.general_place("x", y)["name"] for y in (-20, 100, 200, 300, 400, 600, 1100)],
                         ["Hijaz", "Hijaz", "Bilad al-Sham", "Ifriqiya", "Egypt", "Yemen", "India"])
        f = I.PlaceFinder(I.build_places(self.tables["jplaces"]))
        self.assertEqual(f.find("شرف سيدنا بدر الدين برتبة الحدية"), [], "بدر الدين is a name, not Badr")
        self.assertEqual([p.name for p in f.find("خرج الى بدر")], ["Badr"])
        self.assertEqual(f.find("عليه السلام"), [])

    def test_dates(self):
        r = self.rows["horizons:4"]["date"]
        self.assertEqual(r["hijri"], {"y": 2, "m": 9, "d": 17})
        self.assertEqual(r["jdn"], H.hijri_to_jdn(2, 9, 17))
        self.assertEqual(self.rows["horizons:1"]["date"]["hijri"]["y"], -52, "-53 in the export = 53 BH")
        self.assertEqual(self.rows["horizons:5"]["date"]["precision"], "year")
        self.assertEqual(self.rows["horizons:7"]["date"]["precision"], "month")
        self.assertIn("month 123", self.rows["horizons:11"]["date_error"])
        self.assertIn("1963", self.rows["horizons:12"]["date_error"])
        self.assertNotIn("jdn", self.rows["horizons:12"]["date"])

    def test_repeats(self):
        self.assertNotIn("horizons:2", self.rows)
        self.assertNotIn("horizons:3", self.rows)
        self.assertEqual(self.rows["horizons:1"]["details"], "وقيل: 17 ربيع الاول 53 قبل الهجرة")
        self.assertEqual(self.stats["repeats_dropped"], 1)

    def test_every_row_is_fatimid_and_reviewable(self):
        for r in self.rows.values():
            self.assertEqual((r["section"], r["origin"], r["selected"]), ("fatimid", "horizons", False))
            self.assertTrue(r["sources"])
            self.assertLessEqual(len(r["external_id"]), 96)
        self.assertEqual({r["lang"] for r in self.rows.values()}, {"ar"})

    def test_kinds(self):
        self.assertEqual(self.rows["horizons:1"]["category"], "birth")
        self.assertEqual(self.rows["horizons:7"]["category"], "death")
        self.assertEqual(self.rows["horizons:4"]["category"], "event")


SHEET = """id,status,reason,language,hijri day,month,year,text,source column,codes in text,place column
4,imported,,ar,17,9,2,وقعة بدر الكبرى (ع، م),,ع، م،  عيون الاخبار,
13,imported,,ar,4,5,300,خبر لا مكان له (ف),,ف,
14,left out,no book source,ar,1,7,1100,شرف سيدنا بدر الدين برتبة الحدية,,طرس 1100,
20,left out,English,English,10,1,1386,Ashara Mubaraka held at  Mumbai,,الاقتباسات النورانية 1386,
21,left out,English,English,10,1,1387,Ashara Mubaraka held at  Mumbai,,الاقتباسات النورانية 1387,
22,left out,no book source,ar,1,10,1391,عيد الفطر في ممبئي,,طرس 1391,
23,left out,no book source,ar,1,10,1392,عيد الفطر في ممبئي,,طرس 1392,
24,left out,eye witness,ar,0,9,1385,اْية السنة نور على نور,,الاقتباسات النورانية 1405,
7,imported,,ar,0,6,86,ومات عبد الملك بدمشق (ق) [xii] وقيل غير ذلك,,ق،  ر1335,
"""


class SheetTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        import tempfile
        p = Path(tempfile.mkdtemp()) / "sheet.csv"
        p.write_text(SHEET, encoding="utf-8-sig")
        cls.sheet = I.read_sheet(p)
        rows, cls.stats = I.build_rows(I.parse_dump(DUMP), cls.sheet)
        cls.rows = {r["external_id"]: r for r in rows}

    def test_only_sheet_rows(self):
        self.assertEqual(set(self.rows), {f"horizons:{i}" for i in (4, 13, 14, 20, 21, 22, 23, 24, 7)})
        self.assertEqual(self.stats["translated"], 2)

    def test_codes_column(self):
        self.assertEqual([s["work"] for s in self.rows["horizons:4"]["sources"]], ["Uyun al-Akhbar", "Muntaza al-Akhbar"],
                         "a full name is the same source as its code")
        s = self.rows["horizons:14"]["sources"][0]
        self.assertEqual((s["title"], s["work"]), ("طرس 1100", "Tirs 1100 AH"))
        self.assertEqual([x["work"][:24] for x in self.rows["horizons:7"]["sources"]],
                         ["Kitab al-Manaqib wal-Mat", "Risalah Ramadaniyya 1335"])

    def test_sheet_text_and_date_win(self):
        self.assertEqual(self.rows["horizons:7"]["summary"], "ومات عبد الملك بدمشق وقيل غير ذلك")
        self.assertEqual(self.rows["horizons:24"]["date"]["precision"], "month", "the editor filled in the month")

    def test_dai_of_the_date(self):
        self.assertEqual(I.dai_on(1333, 3, 10), "Syedna Abdullah Badruddin RA")
        self.assertEqual(I.dai_on(1333, 3, 11), "Syedna Taher Saifuddin RA")
        self.assertEqual(I.dai_on(1333), "Syedna Taher Saifuddin RA", "no month: the year's end")
        self.assertEqual(I.dai_on(1385, 7, 19), "Syedna Taher Saifuddin RA")
        self.assertEqual(I.dai_on(1385, 7, 20), "Syedna Mohammed Burhanuddin RA")
        self.assertEqual(I.dai_on(1435, 1, 10), "Syedna Mohammed Burhanuddin RA")
        self.assertEqual(I.dai_on(1440, 9, 1), "Syedna Mufaddal Saifuddin TUS")
        self.assertEqual(self.rows["horizons:20"]["sources"][0]["author"], "Syedna Mohammed Burhanuddin RA")
        r = self.rows["horizons:24"]
        self.assertEqual(r["sources"][0]["author"], "Syedna Mohammed Burhanuddin RA", "the source's own year")
        self.assertIn("source year 1405 differs from the entry's year 1385", r["notes"])

    def test_english_translated(self):
        r = self.rows["horizons:20"]
        self.assertEqual((r["title"], r["lang"]), ("انعقدت العشرة المباركة في ممبئي", "ar"))
        self.assertIn("translated from the English: Ashara Mubaraka held at Mumbai", r["notes"])
        self.assertEqual(I.translate_english("Ashara Mubaraka held at  Surat & Mumbai"),
                         "انعقدت العشرة المباركة في سورت وممبئي")
        self.assertEqual(I.translate_english("Ashara Mubaraka held at -"), "انعقدت العشرة المباركة")
        self.assertIsNone(I.translate_english("Huzurala TUS arrived in Mumbai"))

    def test_yearly_events_are_not_merged(self):
        for i in (20, 21, 22, 23):
            self.assertIsNone(self.rows[f"horizons:{i}"]["details"], i)


if __name__ == "__main__":
    unittest.main()
