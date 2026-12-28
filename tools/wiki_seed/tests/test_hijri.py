import json
import unittest

from _path import REPO

from jadavil_common import hijri


class SharedVectors(unittest.TestCase):
    """Same vectors as test/hijri_test.dart: the Python port must match Dart."""

    @classmethod
    def setUpClass(cls):
        with open(REPO / "test" / "fixtures" / "calendar_vectors.json", encoding="utf-8") as f:
            cls.v = json.load(f)

    def test_western(self):
        for v in self.v["western"]:
            self.assertEqual(hijri.western_to_jdn(v["y"], v["m"], v["d"]), v["jdn"], v)
            self.assertEqual(hijri.jdn_to_western(v["jdn"]), (v["y"], v["m"], v["d"]))

    def test_hijri_misri(self):
        for v in self.v["hijri_misri"]:
            self.assertEqual(hijri.hijri_to_jdn(v["y"], v["m"], v["d"]), v["jdn"], v)
            self.assertEqual(hijri.jdn_to_hijri(v["jdn"]), (v["y"], v["m"], v["d"]))


class Calendar(unittest.TestCase):
    def test_round_trips(self):
        for j in range(1_000_000, 2_600_000, 997):
            w = hijri.jdn_to_western(j)
            self.assertEqual(hijri.western_to_jdn(*w), j)
        for j in range(1_700_000, 2_600_000, 131):
            h = hijri.jdn_to_hijri(j)
            self.assertEqual(hijri.hijri_to_jdn(*h), j)
            self.assertLessEqual(h.day, hijri.hijri_month_length(h.year, h.month))

    def test_cycle_and_leaps(self):
        self.assertEqual(hijri.hijri_to_jdn(31, 1, 1) - hijri.hijri_to_jdn(1, 1, 1), 10631)
        self.assertEqual([y for y in range(1, 31) if hijri.is_hijri_leap(y)],
                         [2, 5, 8, 10, 13, 16, 19, 21, 24, 27, 29])

    def test_adjust(self):
        j = hijri.gregorian_to_jdn(2024, 7, 7)
        self.assertEqual(hijri.jdn_to_hijri(j, adjust_days=1), (1446, 1, 2))
        self.assertEqual(hijri.hijri_to_jdn(1446, 1, 2, adjust_days=1), j)

    def test_historical_years(self):
        self.assertEqual(hijri.historical_to_astronomical(-44), -43)
        self.assertEqual(hijri.historical_to_astronomical(1776), 1776)
        self.assertEqual(hijri.astronomical_to_historical(-43), -44)
        with self.assertRaises(ValueError):
            hijri.historical_to_astronomical(0)

    def test_valid_dates(self):
        self.assertFalse(hijri.is_valid_western(1900, 2, 29))  # Gregorian, not leap
        self.assertTrue(hijri.is_valid_western(1500, 2, 29))   # Julian leap year
        self.assertTrue(hijri.is_valid_western(2000, 2, 29))
        self.assertFalse(hijri.is_valid_western(2023, 4, 31))


if __name__ == "__main__":
    unittest.main()
