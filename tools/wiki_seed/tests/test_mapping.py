import json
import unittest

from _path import FIXTURES

import location
import wikidata
import mapping
from people import looks_like_person
from wikitext import parse_date_page


def load(name):
    with open(FIXTURES / name, encoding="utf-8") as f:
        return json.load(f)


class December26(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.feed = load("feed_12-26.json")
        cls.wt = load("wikitext_12-26.json")
        cls.rows, cls.stats = mapping.build_day(
            12, 26, cls.feed, cls.wt, parse_date_page(cls.wt["wikitext"]))

    def find(self, category, year, needle):
        return next(r for r in self.rows if r["category"] == category
                    and r["date"].get("display_year") == year and needle in r["summary"])

    def test_counts(self):
        by = {}
        for r in self.rows:
            by[r["category"]] = by.get(r["category"], 0) + 1
        extra_selected = 19 - self.stats["selected_merged"]
        self.assertEqual(by["event"], 53 + extra_selected)
        self.assertEqual(by["birth"], 206)
        self.assertEqual(by["death"], 121)
        self.assertEqual(by["observance"], 19 + 3)  # + synthesized parents
        self.assertGreaterEqual(self.stats["selected_merged"], 5)
        self.assertEqual(sum(1 for r in self.rows if r["selected"]), 19)

    def test_selected_blurbs_merge_into_their_events(self):
        def events(year, needle):
            return [r for r in self.rows if r["category"] == "event"
                    and r["date"].get("display_year") == year and needle in r["summary"]]
        # Reworded front-page blurbs of these must not become second cards.
        self.assertEqual(len(events(1776, "Continental Army")), 1)
        self.assertEqual(len(events(1811, "Richmond")), 1)
        self.assertEqual(len(events(2004, "earthquake")), 1)
        self.assertTrue(events(1776, "Continental Army")[0]["selected"])
        # Two different 1943 battles share only "World War II": keep both.
        self.assertEqual(len(events(1943, "World War II")), 2)

    def test_unique_ids(self):
        ids = [r["external_id"] for r in self.rows]
        self.assertEqual(len(ids), len(set(ids)))

    def test_trenton(self):
        r = self.find("event", 1776, "Battle of Trenton")
        d = r["date"]
        self.assertEqual(d["jdn"], 2370091)
        self.assertEqual(d["western"], {"y": 1776, "m": 12, "d": 26})
        self.assertEqual(d["hijri"], {"y": 1190, "m": 11, "d": 16})
        self.assertEqual(r["place"]["name"], "Battle of Trenton")
        self.assertEqual(r["place"]["precision"], "exact")
        self.assertAlmostEqual(r["place"]["lat"], 40.2258, places=3)
        self.assertFalse(r["needs_location"])
        names = [p["name"] for p in r["people"]]
        self.assertIn("George Washington", names)
        self.assertNotIn("Continental Army", names)
        kinds = [s["kind"] for s in r["sources"]]
        self.assertEqual(kinds[0], "wikipedia")
        self.assertEqual(r["sources"][0]["revision"], self.wt["revid"])
        self.assertIn("CC BY-SA", r["sources"][0]["license"])
        self.assertIn("Washington's Crossing", [s.get("title") for s in r["sources"]])

    def test_battle_beats_city(self):
        r = self.find("event", 1862, "Chickasaw Bayou")
        self.assertEqual(r["place"]["name"], "Battle of Chickasaw Bayou")
        self.assertIn("William Tecumseh Sherman", [p["name"] for p in r["people"]])

    def test_city_gets_country_from_description(self):
        r = self.find("event", 1811, "Richmond")
        self.assertEqual(r["place"]["country"], "United States")
        self.assertEqual(r["place"]["region"], "North America")

    def test_births_and_deaths(self):
        b = next(r for r in self.rows if r["category"] == "birth")
        self.assertTrue(b["title"].startswith("Birth of "))
        self.assertEqual(b["people"][0]["role"], "subject")
        d = next(r for r in self.rows if r["category"] == "death" and r["date"]["display_year"] == 2025)
        self.assertEqual(d["title"], "Death of Jean-Louis Gasset")

    def test_nested_observances(self):
        obs = {r["title"]: r for r in self.rows if r["category"] == "observance"}
        # Children get their own title, place and a pointer to the parent.
        fam = obs["Family Day"]
        self.assertEqual(fam["summary"], "Family Day (Vanuatu). Related to Boxing Day.")
        self.assertEqual(fam["place"]["country"], "Vanuatu")
        self.assertEqual(obs["Father's Day"]["place"]["country"], "Bulgaria")
        # List headings prefix the child; each child keeps its own refs.
        pope = obs["Christian feast day: Pope Dionysius"]
        self.assertTrue(any(s["kind"].startswith("citation") for s in pope["sources"]))
        self.assertFalse(any(s["kind"].startswith("citation")
                             for s in obs["Christian feast day: Abadiu of Antinoe"]["sources"]))
        # Real parents the feed leaves out are rebuilt; headings are not.
        boxing = obs["Boxing Day, except when December 26 is a Sunday"]
        self.assertIn("Boxing Day", [s.get("title") for s in boxing["sources"]])
        self.assertIn("Saint Stephen's Day", obs)
        self.assertIn("The second day of the Twelve Days of Christmas", obs)
        self.assertNotIn("Christian feast day", obs)
        self.assertIn("Christian feast day: December 26 (Eastern Orthodox liturgics)", obs)
        # No two observances share a title any more.
        titles = [r["title"] for r in self.rows if r["category"] == "observance"]
        self.assertEqual(len(titles), len(set(titles)))
        ids = [r["external_id"] for r in self.rows]
        self.assertEqual(len(ids), len(set(ids)))

    def test_observances_are_recurring(self):
        obs = [r for r in self.rows if r["category"] == "observance"]
        self.assertTrue(all(r["date"]["recurring"] and "jdn" not in r["date"] for r in obs))
        self.assertFalse(any(r["needs_location"] for r in obs))
        wren = next(r for r in obs if r["title"].startswith("Wren Day"))
        # Ireland (island) vs Isle of Man (more precise): either way, Europe.
        self.assertEqual(wren["place"]["region"], "Europe")

    def test_scores_in_range(self):
        for r in self.rows:
            self.assertGreaterEqual(r["relevance_baseline"], 0.0)
            self.assertLessEqual(r["relevance_baseline"], 1.0)
            self.assertGreaterEqual(r["confidence"], 0.0)
            self.assertLessEqual(r["confidence"], 1.0)
        sel = [r["relevance_baseline"] for r in self.rows if r["selected"]]
        births = [r["relevance_baseline"] for r in self.rows if r["category"] == "birth"]
        self.assertGreater(min(sel), max(births))

    def test_most_items_cited_or_located(self):
        events = [r for r in self.rows if r["category"] == "event"]
        located = sum(1 for r in events if r["place"])
        self.assertGreater(located / len(events), 0.5)
        self.assertGreater(self.stats["with_citation"], 40)


class Synthetic(unittest.TestCase):
    def test_bce_item(self):
        feed = {"events": [{"text": "The assassination of Julius Caesar in Rome.", "year": -44,
                            "pages": []}]}
        rows, _ = mapping.build_day(3, 15, feed)
        d = rows[0]["date"]
        self.assertEqual((d["display_year"], d["year"], d["jdn"]), (-44, -43, 1705426))
        self.assertEqual(d["hijri"], {"y": -685, "m": 3, "d": 25})

    def test_invalid_feb_29(self):
        feed = {"births": [{"text": "Someone, writer", "year": 1900, "pages": []}]}
        rows, stats = mapping.build_day(2, 29, feed)
        self.assertIn("date_error", rows[0])
        self.assertEqual(stats["invalid_dates"], 1)

    def test_country_fallback_and_demonym(self):
        feed = {"events": [
            {"text": "Russian forces hold French forces at the river.", "year": 1806, "pages": []},
            {"text": "A treaty is signed in Egypt.", "year": 1900, "pages": []},
            {"text": "Something happens somewhere.", "year": 1901, "pages": []},
        ]}
        rows, _ = mapping.build_day(12, 26, feed)
        self.assertEqual(rows[0]["place"]["country"], "Russia")
        self.assertEqual(rows[0]["place"]["method"], "text_country")
        self.assertEqual(rows[1]["place"]["country"], "Egypt")
        self.assertGreater(rows[1]["place"]["confidence"], rows[0]["place"]["confidence"])
        self.assertIsNone(rows[2]["place"])
        self.assertTrue(rows[2]["needs_location"])


class Heuristics(unittest.TestCase):
    def test_people(self):
        yes = ["American politician (1732–1799)", "French footballer (born 2005)",
               "Founding Father, U.S. president from 1789 to 1797",
               "United States Army general (1820–1891)", "Sikh guru"]
        no = ["Army of the United States (1775–1784)", "1775–1783 conflict in North America",
              "Country in West Asia", "Sovereign state in Western Europe (1707–1801)",
              "City in Minnesota, United States", "", None]
        for d in yes:
            self.assertTrue(looks_like_person(d), d)
        for d in no:
            self.assertFalse(looks_like_person(d), d)

    def test_precision(self):
        cases = {
            "Country in West Asia": "country",
            "Partially recognised state in the Horn of Africa": "country",
            "City in Virginia, United States": "city",
            "U.S. state": "region",
            "Battle of the American Revolutionary War (December 26, 1776)": "exact",
        }
        for desc, want in cases.items():
            self.assertEqual(location.precision_from_description(desc), want, desc)

    def test_aliases(self):
        self.assertEqual(location.country_record("China")["name"], "People's Republic of China")
        self.assertEqual(location.find_country_in_text("born in South Korea")[0]["name"], "South Korea")



class Fame(unittest.TestCase):
    """What an event's fame is taken from."""

    FRANCE = {"qid": "Q142", "types": ["Q6256"], "links": 330, "lat": 47.0}
    # A city whose type is not in our lists, but someone was born there.
    LYON = {"qid": "Q456", "types": ["Q999999"], "links": 200, "lat": 45.7}
    RIOT = {"qid": "Q1000", "types": ["Q124757"], "links": 3}
    GIANT = {"qid": "Q9", "types": ["Q5"], "links": 240, "birth": "Q456"}
    MINOR = {"qid": "Q10", "types": ["Q5"], "links": 4, "birth": "Q456"}

    def row(self, category, people=()):
        return {"category": category, "selected": False, "pages": [], "people": list(people)}

    def test_places_lend_no_fame(self):
        ents = [self.FRANCE, self.LYON, self.RIOT]
        self.assertEqual(wikidata.fame(self.row("event"), ents, {"Q456"}), 3)
        self.assertEqual(wikidata.fame(self.row("event"), [self.FRANCE, {}], set()), 0)

    def test_a_birth_is_as_famous_as_its_person(self):
        row = self.row("birth", [{"wikidata": "Q10", "role": "subject"}])
        self.assertEqual(wikidata.fame(row, [self.GIANT, self.FRANCE, self.MINOR], set()), 4)
        self.assertEqual(wikidata.fame(self.row("death"), [self.FRANCE, self.GIANT], set()), 240)

    def test_birth_of_a_giant_beats_an_obscure_event(self):
        event = mapping._relevance(self.row("event"), 3)
        self.assertGreater(mapping._relevance(self.row("birth"), 240), event)
        self.assertLess(mapping._relevance(self.row("birth"), 4), event)
        self.assertGreater(mapping._relevance(self.row("event"), 100), event)

    def test_enrich_scores_without_the_places(self):
        ents = {e["qid"]: e for e in (self.FRANCE, self.LYON, self.RIOT, self.GIANT)}

        class Cache:
            def get_many(self, qids):
                return {q: dict(ents[q]) for q in qids if q in ents}
        row = {**self.row("event"), "needs_location": False, "sources": [],
               "place": {"confidence": 0.99, "precision": "city"},
               "pages": [{"wikidata": q, "title": q} for q in ("Q142", "Q456", "Q1000")]}
        birth = {**self.row("birth", [{"wikidata": "Q9", "role": "subject", "confidence": 0.9, "name": "G"}]),
                 "needs_location": False, "sources": [], "place": {"confidence": 0.99, "precision": "city"},
                 "pages": [{"wikidata": "Q9", "title": "G"}]}
        wikidata.enrich([row, birth], Cache())
        self.assertEqual(row["relevance_baseline"], mapping._relevance(row, 3))
        self.assertEqual(birth["relevance_baseline"], mapping._relevance(birth, 240))


if __name__ == "__main__":
    unittest.main()


class FullYearRegressions(unittest.TestCase):
    """Shapes found in the full-year run that the 26 December page lacks."""

    def person(self, title, desc="American astronaut"):
        return {"title": title, "normalizedtitle": title.replace("_", " "),
                "description": desc, "content_urls": {}}

    def test_group_deaths_get_one_row_per_member(self):
        feed = {"deaths": [
            {"year": 1967, "text": "crew of Apollo 1", "pages": [self.person("Gus_Grissom")]},
            {"year": 1967, "text": "crew of Apollo 1", "pages": [self.person("Ed_White_(astronaut)")]},
            {"year": 1967, "text": "crew of Apollo 1", "pages": [self.person("Roger_B._Chaffee")]},
        ]}
        rows, stats = mapping.build_day(1, 27, feed)
        self.assertEqual(sorted(r["title"] for r in rows), [
            "Death of Ed White", "Death of Gus Grissom", "Death of Roger B. Chaffee"])
        self.assertEqual(len({r["external_id"] for r in rows}), 3)
        self.assertEqual(stats["repeats_dropped"], 0)
        self.assertTrue(all(r["summary"].endswith(", crew of Apollo 1") for r in rows))

    def test_renamed_person_is_not_a_group(self):
        feed = {"deaths": [{"year": 1924, "text": "Lenin, Russian revolutionary",
                            "pages": [self.person("Vladimir_Lenin", "Russian revolutionary (1870–1924)")]}]}
        rows, _ = mapping.build_day(1, 21, feed)
        self.assertEqual(rows[0]["title"], "Death of Lenin")

    def test_repeated_selected_blurb_is_dropped(self):
        blurb = {"year": 1885, "text": "The Mikado premieres at the Savoy Theatre.",
                 "pages": [{"title": "The_Mikado", "normalizedtitle": "The Mikado",
                            "description": "comic opera by Gilbert and Sullivan"}]}
        rows, stats = mapping.build_day(3, 14, {"selected": [blurb, dict(blurb)]})
        self.assertEqual(len(rows), 1)
        self.assertEqual(stats["repeats_dropped"], 1)

    def test_abbreviations_do_not_end_the_title(self):
        feed = {"holidays": [
            {"text": "Christian feast day:\nSt. Paul the Apostle (solo feast day)", "pages": []},
            {"text": "Feast of St. Paul's Shipwreck (Malta)", "pages": []},
            {"text": "Boxing Day. If it is a Sunday, it moves.", "pages": []},
        ]}
        rows, _ = mapping.build_day(6, 30, feed)
        self.assertEqual(sorted(r["title"] for r in rows), [
            "Boxing Day", "Christian feast day: St. Paul the Apostle", "Feast of St. Paul's Shipwreck"])

    def test_long_heading_stays_out_of_the_title(self):
        head = ("Sidereal winter solstice's eve celebrations in South and Southeast Asian "
                "cultures; the last day of the six-month Dakshinayana period (see January 14):")
        feed = {"holidays": [{"text": f"{head}\nBhogi (Andhra Pradesh, Tamil Nadu)", "pages": []},
                             {"text": f"{head}\nUruka (Assam)", "pages": []}]}
        rows, _ = mapping.build_day(1, 13, feed)
        self.assertEqual(sorted(r["title"] for r in rows), ["Bhogi", "Uruka"])
        self.assertTrue(all(r["summary"].startswith("Sidereal winter") for r in rows))

    def test_coordinates_on_other_globes_are_not_places(self):
        # Wikidata: an Earth point, a point on Mars (0..360 longitudes), junk.
        self.assertEqual(wikidata._point("Point(31.2357 30.0444)"), (31.2357, 30.0444))
        self.assertIsNone(wikidata._point("<http://www.wikidata.org/entity/Q111> Point(354.47 -1.95)"))
        self.assertEqual(wikidata._point("<http://www.wikidata.org/entity/Q2> Point(10 20)"), (10.0, 20.0))
        self.assertEqual(wikidata._point("Point(190 10)"), (-170.0, 10.0), "folded into -180..180")
        self.assertIsNone(wikidata._point("Point(10 95)"))
        self.assertIsNone(wikidata._point("Point(abc def)"))
        # An entity cached before (old parse, Mars longitude) is still no place.
        self.assertIsNone(wikidata._as_place({"qid": "Q1", "lat": -1.95, "lng": 354.47, "types": []}, {}, None, "x"))
        # The feed: a page on Venus is skipped; the item falls back to its text.
        venus = {"title": "Venera_7", "normalizedtitle": "Venera 7", "description": "Soviet spacecraft",
                 "coordinates": {"lat": -5.0, "lon": 351.0, "globe": "venus"}}
        place = location.resolve("Soviet spacecraft Venera 7 lands on Venus.", [venus])
        self.assertTrue(place is None or place["method"] != "feed_coordinates", place)
        wrapped = {"title": "Somewhere", "normalizedtitle": "Somewhere", "description": "town in Fiji",
                   "coordinates": {"lat": -17.0, "lon": 181.5}}
        got = location.resolve("Something happens in Somewhere.", [wrapped])
        self.assertEqual((got["lng"], got["lat"]), (-178.5, -17.0))


class ServerCountries(unittest.TestCase):
    def test_php_country_table_is_current(self):
        import export_countries
        self.assertEqual(export_countries.OUT.read_text(encoding="utf-8"), export_countries.render(),
                         "re-run tools/wiki_seed/export_countries.py")
        self.assertEqual(export_countries.DART_OUT.read_text(encoding="utf-8"), export_countries.render_dart(),
                         "re-run tools/wiki_seed/export_countries.py")
