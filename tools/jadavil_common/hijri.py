"""Calendar arithmetic shared by the Jadavil seed tools.

An exact port of lib/calendar/hijri.dart. Both are tested against
test/fixtures/calendar_vectors.json, so a change to one must be made to the
other.

* Every date is anchored on an integer Julian Day Number (JDN).
* Western dates: Julian before 15 Oct 1582 (JDN 2299161), Gregorian from
  then on. Years are astronomical (1 BCE = 0, 2 BCE = -1).
* Hijri: tabular Misri / Fatimid calendar (leap years 2,5,8,10,13,16,19,21,
  24,27,29 of the 30-year cycle) with the astronomical (Thursday) epoch,
  JDN 1948439. Year <= 0 is before the Hijra.

Pure stdlib, no I/O.
"""
from __future__ import annotations

from typing import NamedTuple

MISRI_LEAP_YEARS = frozenset({2, 5, 8, 10, 13, 16, 19, 21, 24, 27, 29})
ASTRONOMICAL_EPOCH_JDN = 1948439
CIVIL_EPOCH_JDN = 1948440
GREGORIAN_CUTOVER_JDN = 2299161


class Ymd(NamedTuple):
    year: int
    month: int
    day: int


# --- Western -----------------------------------------------------------------

def gregorian_to_jdn(y: int, m: int, d: int) -> int:
    a = (14 - m) // 12
    yy = y + 4800 - a
    mm = m + 12 * a - 3
    return d + (153 * mm + 2) // 5 + 365 * yy + yy // 4 - yy // 100 + yy // 400 - 32045


def julian_to_jdn(y: int, m: int, d: int) -> int:
    a = (14 - m) // 12
    yy = y + 4800 - a
    mm = m + 12 * a - 3
    return d + (153 * mm + 2) // 5 + 365 * yy + yy // 4 - 32083


def _finish(b: int, c: int) -> Ymd:
    d = (4 * c + 3) // 1461
    e = c - (1461 * d) // 4
    m = (5 * e + 2) // 153
    day = e - (153 * m + 2) // 5 + 1
    month = m + 3 - 12 * (m // 10)
    year = 100 * b + d - 4800 + m // 10
    return Ymd(year, month, day)


def jdn_to_gregorian(jdn: int) -> Ymd:
    a = jdn + 32044
    b = (4 * a + 3) // 146097
    c = a - (146097 * b) // 4
    return _finish(b, c)


def jdn_to_julian(jdn: int) -> Ymd:
    return _finish(0, jdn + 32082)


def western_to_jdn(y: int, m: int, d: int) -> int:
    """Julian before the 1582 cutover, Gregorian after (gap read as Julian)."""
    g = gregorian_to_jdn(y, m, d)
    return g if g >= GREGORIAN_CUTOVER_JDN else julian_to_jdn(y, m, d)


def jdn_to_western(jdn: int) -> Ymd:
    return jdn_to_gregorian(jdn) if jdn >= GREGORIAN_CUTOVER_JDN else jdn_to_julian(jdn)


def is_valid_western(y: int, m: int, d: int) -> bool:
    if not (1 <= m <= 12 and 1 <= d <= 31):
        return False
    return jdn_to_western(western_to_jdn(y, m, d)) == (y, m, d)


def historical_to_astronomical(year: int) -> int:
    """Wikipedia-style year (-44 = 44 BC, no year zero) -> astronomical."""
    if year == 0:
        raise ValueError("there is no year 0 in historical numbering")
    return year + 1 if year < 0 else year


def astronomical_to_historical(year: int) -> int:
    return year - 1 if year <= 0 else year


# --- Hijri -------------------------------------------------------------------

def _leaps_before(year: int, leap_years: frozenset[int]) -> int:
    n = year - 1
    cycles, rem = divmod(n, 30)  # floor semantics, like the Dart helpers
    return cycles * 11 + sum(1 for y in leap_years if y <= rem)


def is_hijri_leap(year: int, leap_years: frozenset[int] = MISRI_LEAP_YEARS) -> bool:
    return ((year - 1) % 30) + 1 in leap_years


def hijri_month_length(year: int, month: int,
                       leap_years: frozenset[int] = MISRI_LEAP_YEARS) -> int:
    if month % 2 == 1:
        return 30
    if month == 12 and is_hijri_leap(year, leap_years):
        return 30
    return 29


def hijri_to_jdn(y: int, m: int, d: int, *,
                 leap_years: frozenset[int] = MISRI_LEAP_YEARS,
                 epoch: int = ASTRONOMICAL_EPOCH_JDN,
                 adjust_days: int = 0) -> int:
    if not 1 <= m <= 12:
        raise ValueError(f"bad Hijri month {m}")
    days_before_year = (y - 1) * 354 + _leaps_before(y, leap_years)
    days_before_month = 29 * (m - 1) + m // 2
    return epoch + days_before_year + days_before_month + d - 1 - adjust_days


def jdn_to_hijri(jdn: int, *,
                 leap_years: frozenset[int] = MISRI_LEAP_YEARS,
                 epoch: int = ASTRONOMICAL_EPOCH_JDN,
                 adjust_days: int = 0) -> Ymd:
    j = jdn + adjust_days

    def to_jdn(y: int, m: int, d: int) -> int:
        return hijri_to_jdn(y, m, d, leap_years=leap_years, epoch=epoch)

    year = ((j - epoch) * 30) // 10631 + 1
    while to_jdn(year, 1, 1) > j:
        year -= 1
    while to_jdn(year + 1, 1, 1) <= j:
        year += 1
    month = 1
    while month < 12 and to_jdn(year, month + 1, 1) <= j:
        month += 1
    return Ymd(year, month, j - to_jdn(year, month, 1) + 1)
