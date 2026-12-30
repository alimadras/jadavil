<?php
// Shared look of the Jadavil admin pages (same palette as Lisanish admin).
declare(strict_types=1);

function h($v): string {
    return htmlspecialchars((string)$v, ENT_QUOTES, 'UTF-8');
}

/** Flash message across the post/redirect/get hop. */
function jdv_flash(?string $kind = null, ?string $msg = null): ?array {
    if (session_status() === PHP_SESSION_NONE) session_start();
    if ($kind !== null) {
        $_SESSION['jdv_flash'] = [$kind, $msg];
        return null;
    }
    $f = $_SESSION['jdv_flash'] ?? null;
    unset($_SESSION['jdv_flash']);
    return $f;
}

/** Redirect back (PRG) keeping the query string. */
function jdv_redirect(string $page): void {
    $qs = $_SERVER['QUERY_STRING'] ?? '';
    header('Location: ' . $page . ($qs === '' ? '' : '?' . $qs), true, 303);
    exit;
}

function jdv_admin_head(string $title, string $active): void {
    $counts = jdv_admin_counts();
    $nav = [
        'jadavil.php' => ['Overview', 'home', null],
        'jadavil_candidates.php' => ['Seed queue', 'candidates', $counts['candidates']],
        'jadavil_reports.php' => ['Reports', 'reports', $counts['reports']],
        'jadavil_events.php' => ['Events', 'events', $counts['disputed']],
        'jadavil_corrections.php' => ['Corrections', 'corrections', $counts['corrections_open']],
        'jadavil_readers.php' => ['Readers', 'readers', null],
        'jadavil_access.php' => ['Fatimid access', 'access', $counts['access_pending']],
        'jadavil_support.php' => ['Support', 'support', null],
    ];
    ?>
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title><?= h($title) ?> · Jadavil admin</title>
<meta name="viewport" content="width=device-width, initial-scale=1">
<style>
  :root { --navy:#0B2545; --gold:#C9A24B; --cream:#F5F0E3; --border:#d8d3c4; --muted:#6b6357; --danger:#b1442c; --ok:#2e7d47; }
  * { box-sizing: border-box; }
  body { margin:0; font:14px/1.45 -apple-system, system-ui, sans-serif; color:#1c1c1c; background:var(--cream); }
  header { background:var(--navy); color:#fff; padding:12px 20px; display:flex; align-items:center; gap:24px; flex-wrap:wrap; }
  header h1 { font-size:18px; margin:0; }
  nav a { color:#d8d3c4; text-decoration:none; margin-right:10px; padding:6px 10px; border-radius:4px; display:inline-block; }
  nav a.active { background:var(--gold); color:var(--navy); font-weight:600; }
  nav .n { background:#ffffff22; border-radius:9px; padding:0 6px; font-size:11px; margin-left:4px; }
  main { padding:20px; max-width:1400px; margin:0 auto; }
  h2 { margin-top:0; color:var(--navy); }
  table { border-collapse:collapse; width:100%; background:#fff; border:1px solid var(--border); }
  th, td { padding:7px 9px; border-bottom:1px solid var(--border); text-align:left; vertical-align:top; }
  th { background:#eee6d1; font-weight:600; }
  .muted { color:var(--muted); font-size:12px; }
  .pill { display:inline-block; padding:1px 8px; border-radius:10px; font-size:11px; background:#eee6d1; color:var(--navy); }
  .pill.disputed { background:#f6dcd3; color:#7a2e17; } .pill.verified { background:#ddebd8; color:#24502a; }
  .pill.removed, .pill.hidden { background:#ddd; color:#555; }
  .btn { padding:5px 11px; border:1px solid var(--border); background:#fff; border-radius:4px; cursor:pointer; font:inherit; }
  .btn.primary { background:var(--ok); color:#fff; border-color:var(--ok); }
  .btn.danger { background:var(--danger); color:#fff; border-color:var(--danger); }
  .toolbar { display:flex; align-items:center; gap:10px; margin:12px 0; flex-wrap:wrap; }
  .flash { padding:10px 14px; border-radius:4px; margin:12px 0; }
  .flash.ok { background:#e2f0dc; color:#2e7d47; border:1px solid #b6d4a7; }
  .flash.err { background:#fadada; color:#a03526; border:1px solid #e2a9a1; }
  .cards { display:grid; grid-template-columns:repeat(auto-fill, minmax(200px, 1fr)); gap:12px; }
  .card { background:#fff; border:1px solid var(--border); border-radius:4px; padding:14px; }
  .kpi { font-size:26px; font-weight:700; color:var(--navy); }
  input[type=text], input[type=number], select { padding:4px 6px; font:inherit; }
  .rtl { direction:rtl; }
  .pager a { margin-right:10px; }
</style>
</head>
<body>
<header>
  <h1>جداول Jadavil · Admin</h1>
  <nav>
    <?php foreach ($nav as $href => [$label, $key, $n]): ?>
      <a href="<?= h($href) ?>" class="<?= $key === $active ? 'active' : '' ?>"><?= h($label) ?><?php if ($n): ?><span class="n"><?= (int)$n ?></span><?php endif; ?></a>
    <?php endforeach; ?>
  </nav>
</header>
<main>
<?php $f = jdv_flash(); if ($f): ?><div class="flash <?= h($f[0]) ?>"><?= h($f[1]) ?></div><?php endif;
}

function jdv_admin_foot(): void {
    echo "</main>\n</body>\n</html>\n";
}

/** "1776", "44 BCE", plus "26 December". */
function jdv_admin_date(array $r): string {
    $months = ['January','February','March','April','May','June','July','August','September','October','November','December'];
    $y = $r['date_display_year'] ?? null;
    $year = $y === null ? '' : ((int)$y < 0 ? (-(int)$y) . ' BCE' : (string)$y);
    return trim(((int)$r['date_day']) . ' ' . $months[(int)$r['date_month'] - 1] . ' ' . $year);
}

function jdv_pager(int $offset, int $count, ?int $total = null): string {
    $q = $_GET;
    $out = '<div class="pager">';
    if ($offset > 0) {
        $q['o'] = max(0, $offset - ADMIN_PAGE);
        $out .= '<a href="?' . h(http_build_query($q)) . '">‹ Previous</a>';
    }
    if ($count >= ADMIN_PAGE && ($total === null || $offset + ADMIN_PAGE < $total)) {
        $q['o'] = $offset + ADMIN_PAGE;
        $out .= '<a href="?' . h(http_build_query($q)) . '">Next ›</a>';
    }
    return $out . '</div>';
}
