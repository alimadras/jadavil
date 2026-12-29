import json
import unittest

from _path import FIXTURES

from wikitext import normalize_title, parse_citation, parse_date_page

SAMPLE = """\
==Events==
===Pre-1600===
*[[44 BC]] &ndash; [[Julius Caesar]] is assassinated in the [[Theatre of Pompey|Theatre]].<ref>{{cite book |last=Smith |first=J. |title=Rome [[Republic|Falls]] |publisher=OUP |year=2001 |page=12}}</ref>
*[[AD 69|69]] &ndash; Something happens.<ref name=a>{{cite web |title=A site |url=https://example.org |website=Example}}</ref>
* 1862 &ndash; A second item.<ref name=a />
==Births==
*[[1194]] &ndash; [[Frederick II, Holy Roman Emperor]] (d. 1250)
==Holidays and observances==
*[[Boxing Day]] (Commonwealth)
**[[Day of Good Will]] (South Africa)<ref>{{cite web |title=Holidays SA |url=https://example.org/sa}}</ref>
*Plain observance
==References==
*[[1999]] &ndash; ignored
"""


class ParseSample(unittest.TestCase):
    def setUp(self):
        self.lines = parse_date_page(SAMPLE)

    def test_sections_and_years(self):
        self.assertEqual([(l.section, l.year) for l in self.lines], [
            ("events", -44), ("events", 69), ("events", 1862),
            ("births", 1194), ("holidays", None), ("holidays", None), ("holidays", None),
        ])

    def test_plain_text_and_links(self):
        caesar = self.lines[0]
        self.assertEqual(caesar.text, "Julius Caesar is assassinated in the Theatre.")
        self.assertEqual(caesar.links, ["julius caesar", "theatre of pompey"])

    def test_citations(self):
        c = self.lines[0].citations[0]
        self.assertEqual((c.kind, c.title, c.author, c.publisher, c.date, c.page),
                         ("book", "Rome Falls", "Smith, J.", "OUP", "2001", "12"))
        # Named ref defined once, reused by a self-closing tag.
        self.assertEqual(self.lines[1].citations[0].url, "https://example.org")
        self.assertEqual(self.lines[2].citations[0].title, "A site")

    def test_holiday_sub_items_are_own_lines(self):
        # Same shape as the feed's nested items: "<parent>\n<child>".
        parent, child, plain = self.lines[4:7]
        self.assertEqual(parent.text, "Boxing Day (Commonwealth)")
        self.assertEqual(child.text, "Boxing Day (Commonwealth)\nDay of Good Will (South Africa)")
        self.assertEqual(child.links, ["day of good will"])
        self.assertEqual([c.title for c in child.citations], ["Holidays SA"])
        self.assertEqual(parent.citations, [])
        self.assertEqual(plain.text, "Plain observance")

    def test_plain_ref_becomes_text_citation(self):
        c = parse_citation("Reuter, Timothy (trans.) ''The Annals of Fulda''. p. 121")
        self.assertEqual(c.kind, "text")
        self.assertEqual(c.title, "Reuter, Timothy (trans.) The Annals of Fulda. p. 121")

    def test_normalize_title(self):
        self.assertEqual(normalize_title("Battle_of_Trenton"), "battle of trenton")


class ParseRealPage(unittest.TestCase):
    """December 26 as fetched on 2026-12-29 (revid in the fixture)."""

    @classmethod
    def setUpClass(cls):
        with open(FIXTURES / "wikitext_12-26.json", encoding="utf-8") as f:
            cls.lines = parse_date_page(json.load(f)["wikitext"])

    def count(self, section):
        return sum(1 for l in self.lines if l.section == section)

    def test_counts_match_feed(self):
        self.assertEqual(self.count("events"), 53)
        self.assertEqual(self.count("births"), 206)

    def test_trenton_citation(self):
        line = next(l for l in self.lines if l.year == 1776 and "Trenton" in l.text)
        self.assertTrue(line.text.startswith("American Revolutionary War: In the Battle of Trenton"))
        titles = [c.title for c in line.citations]
        self.assertIn("Washington's Crossing", titles)


if __name__ == "__main__":
    unittest.main()
