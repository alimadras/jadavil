<?php
// Calendar arithmetic for the Jadavil server. Third twin of
// lib/calendar/hijri.dart and tools/jadavil_common/hijri.py; all three are
// tested against test/fixtures/calendar_vectors.json (CI: server tests).
//
// JDN anchored. Western: Julian before 1582-10-15 (JDN 2299161), Gregorian
// after; astronomical years (1 BCE = 0). Hijri: tabular Misri / Fatimid
// (leap years 2,5,8,10,13,16,19,21,24,27,29), astronomical epoch 1948439.

declare(strict_types=1);

const JDV_GREGORIAN_CUTOVER = 2299161;
const JDV_HIJRI_EPOCH = 1948439;
const JDV_MISRI_LEAPS = [2, 5, 8, 10, 13, 16, 19, 21, 24, 27, 29];

/** Floor division (PHP's intdiv truncates toward zero). */
function jdv_fdiv(int $a, int $b): int {
    $q = intdiv($a, $b);
    return ($a % $b !== 0 && (($a < 0) !== ($b < 0))) ? $q - 1 : $q;
}

function jdv_fmod(int $a, int $b): int {
    return $a - $b * jdv_fdiv($a, $b);
}

function jdv_gregorian_to_jdn(int $y, int $m, int $d): int {
    $a = jdv_fdiv(14 - $m, 12);
    $yy = $y + 4800 - $a;
    $mm = $m + 12 * $a - 3;
    return $d + jdv_fdiv(153 * $mm + 2, 5) + 365 * $yy + jdv_fdiv($yy, 4)
        - jdv_fdiv($yy, 100) + jdv_fdiv($yy, 400) - 32045;
}

function jdv_julian_to_jdn(int $y, int $m, int $d): int {
    $a = jdv_fdiv(14 - $m, 12);
    $yy = $y + 4800 - $a;
    $mm = $m + 12 * $a - 3;
    return $d + jdv_fdiv(153 * $mm + 2, 5) + 365 * $yy + jdv_fdiv($yy, 4) - 32083;
}

function jdv_western_to_jdn(int $y, int $m, int $d): int {
    $g = jdv_gregorian_to_jdn($y, $m, $d);
    return $g >= JDV_GREGORIAN_CUTOVER ? $g : jdv_julian_to_jdn($y, $m, $d);
}

/** @return int[] [year, month, day] */
function jdv_jdn_to_western(int $jdn): array {
    if ($jdn >= JDV_GREGORIAN_CUTOVER) {
        $a = $jdn + 32044;
        $b = jdv_fdiv(4 * $a + 3, 146097);
        $c = $a - jdv_fdiv(146097 * $b, 4);
    } else {
        $b = 0;
        $c = $jdn + 32082;
    }
    $d = jdv_fdiv(4 * $c + 3, 1461);
    $e = $c - jdv_fdiv(1461 * $d, 4);
    $m = jdv_fdiv(5 * $e + 2, 153);
    $day = $e - jdv_fdiv(153 * $m + 2, 5) + 1;
    $month = $m + 3 - 12 * jdv_fdiv($m, 10);
    $year = 100 * $b + $d - 4800 + jdv_fdiv($m, 10);
    return [$year, $month, $day];
}

function jdv_is_valid_western(int $y, int $m, int $d): bool {
    if ($m < 1 || $m > 12 || $d < 1 || $d > 31) return false;
    return jdv_jdn_to_western(jdv_western_to_jdn($y, $m, $d)) === [$y, $m, $d];
}

function jdv_hijri_to_jdn(int $y, int $m, int $d): int {
    $n = $y - 1;
    $cycles = jdv_fdiv($n, 30);
    $rem = jdv_fmod($n, 30);
    $leaps = $cycles * 11;
    foreach (JDV_MISRI_LEAPS as $ly) {
        if ($ly <= $rem) $leaps++;
    }
    return JDV_HIJRI_EPOCH + $n * 354 + $leaps + 29 * ($m - 1) + intdiv($m, 2) + $d - 1;
}

/** @return int[] [year, month, day] */
function jdv_jdn_to_hijri(int $jdn): array {
    $year = jdv_fdiv(($jdn - JDV_HIJRI_EPOCH) * 30, 10631) + 1;
    while (jdv_hijri_to_jdn($year, 1, 1) > $jdn) $year--;
    while (jdv_hijri_to_jdn($year + 1, 1, 1) <= $jdn) $year++;
    $month = 1;
    while ($month < 12 && jdv_hijri_to_jdn($year, $month + 1, 1) <= $jdn) $month++;
    return [$year, $month, $jdn - jdv_hijri_to_jdn($year, $month, 1) + 1];
}
