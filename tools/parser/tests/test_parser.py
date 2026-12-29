import csv
import json
import tempfile
import unittest
from pathlib import Path

import _path  # noqa: F401
from jadavil_common import hijri as H

import dates
import extract
import jadavil_parse
from make_files import write_docx, write_xlsx
from readers import read_any

CHRONOLOGY = """A short chronology

The Fatimid caliphate was proclaimed in Raqqada in 297 AH (909 CE). Imam al-Mahdi Billah entered the city on 20 Rabi al-Akhir 297 AH.

Imam al-Mustansir Billah died on 18 Zilhaj 487 AH in Cairo. He had ruled for sixty years.

15 Rajab 1229 AH
Syedna Abdeali Saifuddin founded the Jamea in Surat.

He was born on March 12, 1095 in Clermont, France. The First Crusade lasted 1096–1099.

توفي في ١٥ رجب ٤٨٧ هـ
"""


def run(files, *extra):
    tmp = Path(tempfile.mkdtemp())
    out, review = tmp / "c.jsonl", tmp / "r.csv"
    logs = []
    args = jadavil_parse.argparse.Namespace(
        out=out, review=review, title=None, calendar="western", category=None, section="general", relevance=0.3,
        min_confidence=0.0, places=None, people=None, profile=None, save_profile=None, upload=False)
    for k, v in zip(extra[::2], extra[1::2]):
        setattr(args, k, v)
    rows, report = jadavil_parse.parse_files([Path(f) for f in files], args, log=logs.append)
    return rows, report, logs


class DatesTest(unittest.TestCase):
    def one(self, text):
        found = dates.find_dates(text)
        self.assertEqual(len(found), 1, f"{text!r}: {found}")
        d = found[0]
        return d.calendar, d.year, d.month, d.day, d.precision

    def test_western(self):
        self.assertEqual(self.one("On 12 March 1095 he spoke."), ("western", 1095, 3, 12, "day"))
        self.assertEqual(self.one("on March 12, 1095 in Clermont"), ("western", 1095, 3, 12, "day"))
        self.assertEqual(self.one("the 12th of March 1095"), ("western", 1095, 3, 12, "day"))
        self.assertEqual(self.one("In Sept. 1453"), ("western", 1453, 9, None, "month"))
        self.assertEqual(self.one("Caesar died in 44 BC."), ("western", -43, None, None, "year"))
        self.assertEqual(self.one("c. 970 the city grew"), ("western", 970, None, None, "approximate"))
        self.assertEqual(self.one("dated 1095-03-12"), ("western", 1095, 3, 12, "day"))
        self.assertEqual(self.one("In 1453 the city fell"), ("western", 1453, None, None, "year"))

    def test_hijri(self):
        self.assertEqual(self.one("on 15 Rajab al-Asab 487 AH"), ("hijri", 487, 7, 15, "day"))
        self.assertEqual(self.one("in Rajab 487 AH"), ("hijri", 487, 7, None, "month"))
        self.assertEqual(self.one("born 5 Moharram 1300 H."), ("hijri", 1300, 1, 5, "day"))
        self.assertEqual(self.one("in 359 A.H."), ("hijri", 359, None, None, "year"))
        self.assertEqual(self.one("on 2 Dhu al-Hijjah 1440"), ("hijri", 1440, 12, 2, "day"))
        self.assertEqual(self.one("توفي في ١٥ رجب ٤٨٧ هـ"), ("hijri", 487, 7, 15, "day"))

    def test_ranges_and_noise(self):
        d = dates.find_dates("The crusade lasted 1096–1099.")[0]
        self.assertEqual((d.year, d.year_end, d.precision), (1096, 1099, "year"))
        d = dates.find_dates("He ruled from 1094-95.")[0]
        self.assertEqual((d.year, d.year_end), (1094, 1095))
        for noise in ["He had 1200 soldiers.", "pages 120–135", "Call 555 1234", "May he rest."]:
            self.assertEqual(dates.find_dates(noise), [], noise)

    def test_cells(self):
        self.assertEqual(dates.parse_date_value(1095).precision, "year")
        self.assertEqual(dates.parse_date_value("44 BC").year, -43)
        d = dates.parse_date_value("15 Rajab 487", calendar_hint="hijri")
        self.assertEqual((d.calendar, d.year, d.month, d.day), ("hijri", 487, 7, 15))
        self.assertIsNone(dates.parse_date_value("unknown"))


class ProseTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())

    def test_chronology(self):
        p = self.tmp / "chronology.txt"
        p.write_text(CHRONOLOGY, encoding="utf-8")
        rows, report, _ = run([p])
        by = {r["title"]: r for r in rows}
        r = by["The Fatimid caliphate was proclaimed in Raqqada"]
        self.assertEqual((r["date"]["calendar_origin"], r["date"]["precision"]), ("hijri", "year"),
                         "297 AH (909 CE) is one candidate, kept in Hijri")
        self.assertEqual(r["date"]["hijri"], {"y": 297, "m": 1, "d": 1})
        r = by["Imam al-Mustansir Billah died in Cairo"]
        self.assertEqual(r["category"], "death")
        self.assertEqual(r["date"]["hijri"], {"y": 487, "m": 12, "d": 18})
        jdn = H.hijri_to_jdn(487, 12, 18)
        self.assertEqual(r["date"]["jdn"], jdn)
        w = H.jdn_to_western(jdn)
        self.assertEqual((r["date"]["year"], r["date"]["month"], r["date"]["day"]), (w.year, w.month, w.day))
        self.assertEqual(r["place"]["name"], "Cairo")
        self.assertEqual(r["place"]["country"], "Egypt")
        self.assertEqual([p["name"] for p in r["people"]], ["Imam al-Mustansir Billah"])
        self.assertEqual(r["sources"][0]["title"], "chronology")
        self.assertIn("paragraph", r["sources"][0]["page"])
        self.assertIn("18 Zilhaj 487 AH", r["sources"][0]["quote"])
        # A bare date heading takes the next line as its text.
        r = by["Syedna Abdeali Saifuddin founded the Jamea in Surat"]
        self.assertEqual(r["date"]["hijri"], {"y": 1229, "m": 7, "d": 15})
        self.assertEqual(r["place"]["name"], "Surat")
        r = by["He was born in Clermont, France"]
        self.assertEqual((r["category"], r["date"]["calendar_origin"]), ("birth", "western"))
        self.assertEqual(r["place"]["country"], "France")
        self.assertIn("The First Crusade lasted", by)
        self.assertEqual(by["The First Crusade lasted"]["people"], [], "an event name is not a person")
        arabic = [r for r in rows if r["title"].startswith("توفي")]
        self.assertEqual(arabic[0]["date"]["hijri"], {"y": 487, "m": 7, "d": 15})
        self.assertEqual(report["files"], 1)
        self.assertEqual(report["candidates"], len(rows))
        # Every row has what the server requires.
        for r in rows:
            self.assertTrue(r["sources"] and r["title"] and r["summary"] and r["dedupe_key"])
            self.assertEqual(r["origin"], "document_parser")
            if "date_error" not in r:
                d = r["date"]
                self.assertEqual(d["display_year"], d["year"] if d["year"] > 0 else d["year"] - 1)
                self.assertEqual(H.western_to_jdn(d["year"], d["month"], d["day"]), d["jdn"])

    def test_ids_are_stable_and_dupes_dropped(self):
        p = self.tmp / "a.txt"
        p.write_text("Jerusalem fell on 15 July 1099.\n\nJerusalem fell on 15 July 1099.\n", encoding="utf-8")
        rows1, rep, _ = run([p])
        rows2, _, _ = run([p])
        self.assertEqual([r["external_id"] for r in rows1], [r["external_id"] for r in rows2])
        self.assertEqual(len(rows1), 1)
        self.assertEqual(rep["duplicates_dropped"], 1)

    def test_docx(self):
        p = self.tmp / "history.docx"
        write_docx(p, ["Notes", "Al-Azhar mosque was completed in Cairo on 7 Ramadan 361 AH.", "No date here."])
        rows, _, _ = run([p])
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["title"], "Al-Azhar mosque was completed in Cairo")
        self.assertEqual(rows[0]["sources"][0]["page"], "paragraph 2")

    def test_known_people_and_places(self):
        p = self.tmp / "a.txt"
        p.write_text("On 1 Moharram 1300 AH the dai visited Galiakot.", encoding="utf-8")
        people = self.tmp / "people.txt"
        people.write_text("the dai\n", encoding="utf-8")
        places = self.tmp / "places.txt"
        places.write_text("# name, country\nGaliakot, India\n", encoding="utf-8")
        rows, _, _ = run([p], "people", str(people), "places", str(places))
        self.assertEqual(rows[0]["place"]["name"], "Galiakot")
        self.assertEqual(rows[0]["place"]["region"], "Asia")
        self.assertEqual(rows[0]["people"][0]["method"], "list")


class TableTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())

    def test_xlsx_with_hijri_and_date_cells(self):
        p = self.tmp / "events.xlsx"
        serial = 45391  # 9 April 2024 in the 1900 system
        write_xlsx(p, [
            ["Date (AH)", "Date", "Event", "Description", "City", "Country", "People", "Source"],
            ["1 Shawwal 1445", serial, "Eid al-Fitr", "The month of fasting ends.", "Mumbai", "India",
             "Syedna Mufaddal Saifuddin", "Community calendar"],
            [None, 1095, "Council of Clermont", None, None, "France", None, None],
            ["15 Rajab 1229", None, None, None, None, None, None, None],
            [None, None, "No date at all", "x", None, None, None, None],
        ], date_cells={(1, 1)}, leading_rows=1)
        kind, tables = read_any(p)
        self.assertEqual(kind, "table")
        self.assertEqual(tables[0].headers[:3], ["Date (AH)", "Date", "Event"])
        self.assertEqual(str(tables[0].rows[0][1]), "2024-04-09", "a date-styled serial is a date")
        rows, report, logs = run([p])
        self.assertEqual(len(rows), 2)
        eid = rows[0]
        self.assertEqual(eid["date"]["hijri"], {"y": 1445, "m": 10, "d": 1})
        self.assertEqual((eid["date"]["year"], eid["date"]["month"], eid["date"]["day"]), (2024, 4, 9),
                         "1 Shawwal 1445 = 9 Apr 2024 (Misri)")
        self.assertEqual((eid["place"]["name"], eid["place"]["country"], eid["place"]["region"]), ("Mumbai", "India", "Asia"))
        self.assertEqual(eid["people"][0]["name"], "Syedna Mufaddal Saifuddin")
        self.assertEqual(eid["sources"][1], {"kind": "cited", "title": "Community calendar"})
        self.assertEqual(eid["sources"][0]["page"], "Chronology, row 3")
        council = rows[1]
        self.assertEqual((council["date"]["precision"], council["date"]["year"]), ("year", 1095))
        self.assertEqual(council["place"]["precision"], "country")
        self.assertEqual(report["skipped_rows"], 2)
        self.assertTrue(any("columns" in l for l in logs))

    def test_csv_year_month_day_and_profile(self):
        p = self.tmp / "list.csv"
        p.write_text("Yr;Mon;Dy;What;Where\n1453;May;29;Fall of Constantinople;Constantinople\n", encoding="utf-8")
        rows, _, logs = run([p])
        self.assertEqual(rows, [], "headers it cannot map")
        self.assertTrue(any("no date column" in l for l in logs))
        prof = self.tmp / "p.json"
        prof.write_text(json.dumps({"columns": {"year": "Yr", "month": "Mon", "day": "Dy", "title": "What",
                                                "place": "Where"}}), encoding="utf-8")
        rows, _, _ = run([p], "profile", str(prof))
        self.assertEqual(len(rows), 1)
        d = rows[0]["date"]
        self.assertEqual((d["year"], d["month"], d["day"], d["precision"]), (1453, 5, 29, "day"))
        self.assertEqual(rows[0]["place"]["name"], "Constantinople")

    def test_guess_and_save_profile(self):
        self.assertEqual(extract.guess_columns(["Hijri Date", "Event", "Location", "Notes", "Reference"]),
                         {"hijri_date": "Hijri Date", "title": "Event", "place": "Location", "source": "Reference"})
        p = self.tmp / "a.csv"
        p.write_text("Date,Event\n12 March 1095,Speech\n", encoding="utf-8")
        out = self.tmp / "prof.json"
        rows, _, _ = run([p], "save_profile", str(out))
        self.assertEqual(json.loads(out.read_text())["columns"], {"date": "Date", "title": "Event"})


class CliTest(unittest.TestCase):
    def test_main_writes_jsonl_and_review(self):
        tmp = Path(tempfile.mkdtemp())
        p = tmp / "c.txt"
        p.write_text(CHRONOLOGY, encoding="utf-8")
        out, review = tmp / "o.jsonl", tmp / "r.csv"
        self.assertEqual(jadavil_parse.main([str(p), "--out", str(out), "--review", str(review), "--section", "fatimid"]), 0)
        lines = [json.loads(l) for l in out.read_text(encoding="utf-8").splitlines()]
        self.assertTrue(lines and all(l["section"] == "fatimid" for l in lines))
        self.assertTrue(all("notes" not in l for l in lines))
        with review.open(encoding="utf-8") as f:
            rev = list(csv.DictReader(f))
        self.assertEqual(len(rev), len(lines))
        self.assertTrue(any(r["hijri"].endswith("AH") for r in rev))
        self.assertEqual(jadavil_parse.main([str(tmp / "missing.docx"), "--out", str(out)]), 1)


if __name__ == "__main__":
    unittest.main()
