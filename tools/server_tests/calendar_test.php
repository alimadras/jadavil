<?php
// PHP twin of test/hijri_test.dart + tools/wiki_seed/tests/test_hijri.py:
// the server's calendar must agree with the app and the seed tools.
// Run: php tools/server_tests/calendar_test.php
declare(strict_types=1);

require __DIR__ . '/../admin/_jadavil_calendar.php';

$v = json_decode((string)file_get_contents(__DIR__ . '/../../test/fixtures/calendar_vectors.json'), true);
$fail = 0;
$check = function (bool $ok, string $what) use (&$fail) {
    if (!$ok) { $fail++; fwrite(STDERR, "FAIL $what\n"); }
};

foreach ($v['western'] as $w) {
    $jdn = jdv_western_to_jdn($w['y'], $w['m'], $w['d']);
    $check($jdn === $w['jdn'], "western {$w['y']}-{$w['m']}-{$w['d']}: got $jdn want {$w['jdn']}");
    $check(jdv_jdn_to_western($w['jdn']) === [$w['y'], $w['m'], $w['d']], "jdn_to_western {$w['jdn']}");
}
foreach ($v['hijri_misri'] as $h) {
    $jdn = jdv_hijri_to_jdn($h['y'], $h['m'], $h['d']);
    $check($jdn === $h['jdn'], "hijri {$h['y']}-{$h['m']}-{$h['d']}: got $jdn want {$h['jdn']}");
    $check(jdv_jdn_to_hijri($h['jdn']) === [$h['y'], $h['m'], $h['d']], "jdn_to_hijri {$h['jdn']}");
}

// Round trips over a wide range, both calendars.
for ($jdn = 1500000; $jdn <= 2600000; $jdn += 997) {
    [$y, $m, $d] = jdv_jdn_to_western($jdn);
    $check(jdv_western_to_jdn($y, $m, $d) === $jdn, "western round trip $jdn");
    [$hy, $hm, $hd] = jdv_jdn_to_hijri($jdn);
    $check(jdv_hijri_to_jdn($hy, $hm, $hd) === $jdn, "hijri round trip $jdn");
}
$check(!jdv_is_valid_western(1900, 2, 29), '1900-02-29 invalid (Gregorian)');
$check(jdv_is_valid_western(1500, 2, 29), '1500-02-29 valid (Julian)');
$check(!jdv_is_valid_western(1582, 10, 10), '1582-10-10 is in the cutover gap');

// Hijri month lengths: 1442 is cycle position 2 (leap), 1446 is not.
$check(jdv_hijri_to_jdn(1443, 1, 1) - jdv_hijri_to_jdn(1442, 12, 1) === 30, '1442 Zilhaj = 30');
$check(jdv_hijri_to_jdn(1447, 1, 1) - jdv_hijri_to_jdn(1446, 12, 1) === 29, '1446 Zilhaj = 29');

if ($fail) { fwrite(STDERR, "$fail failures\n"); exit(1); }
echo "calendar: ok\n";
