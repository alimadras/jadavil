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
        self.assertEqual(len(self.tables["jadwalmain"]), 19)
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
                          self.stats["skipped_no_book"]), (2, 1, 1))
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


if __name__ == "__main__":
    unittest.main()
