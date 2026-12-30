<?php
// Jadavil admin: disputed / contested / overridden events, and overrides.
declare(strict_types=1);
require_once __DIR__ . '/_jadavil_admin.php';
require_once __DIR__ . '/_jadavil_admin_layout.php';

$actor = jdv_admin_actor();
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    jdv_csrf_check();
    $status = (string)($_POST['status'] ?? '');
    $ok = jdv_admin_override($actor, (int)($_POST['id'] ?? 0), $status === 'clear' ? null : $status,
                             (string)($_POST['note'] ?? ''));
    jdv_flash($ok ? 'ok' : 'err', $ok ? ($status === 'clear' ? 'Override cleared: the community decides again.' : "Set to $status.") : 'Not changed.');
    jdv_redirect('jadavil_events.php');
}
$view = in_array($_GET['view'] ?? '', ['contested', 'overridden'], true) ? $_GET['view'] : 'disputed';
$q = trim((string)($_GET['q'] ?? ''));
$offset = max(0, (int)($_GET['o'] ?? 0));
$rows = jdv_admin_events($view, $q, $offset);
jdv_admin_head('Events', 'events');
?>
<h2>Events</h2>
<form method="get" class="toolbar">
  <?php foreach (['disputed' => 'Disputed', 'contested' => 'Votes both ways', 'overridden' => 'Overridden'] as $k => $l): ?>
    <a class="btn <?= $view === $k && $q === '' ? 'primary' : '' ?>" href="?view=<?= $k ?>"><?= $l ?></a>
  <?php endforeach; ?>
  <input type="hidden" name="view" value="<?= h($view) ?>">
  <input type="text" name="q" placeholder="Event id or title" value="<?= h($q) ?>">
  <button class="btn">Find</button>
</form>
<p class="muted">Every published event is verified. It turns disputed when readers' "not true" weight reaches <?= h(JDV_RULES['verdict']['min_weight']) ?>
  and is ≥ <?= h(JDV_RULES['verdict']['disputed_ratio'] * 100) ?>% of all verdicts (only older apps still send verdicts: readers now
  propose <a href="jadavil_corrections.php">corrections</a>, which change the event itself). An override wins.</p>
<table>
  <tr><th>Event</th><th>Status</th><th>True / not true</th><th>Corrected</th><th>Override</th></tr>
  <?php foreach ($rows as $r): $corr = json_decode((string)$r['corrections'], true) ?: []; ?>
    <tr>
      <td><strong><?= h($r['title']) ?></strong><br><span class="muted">#<?= (int)$r['id'] ?> · <?= h(jdv_admin_date($r)) ?> · <?= h($r['category']) ?>
        · <?= (int)$r['comments'] ?> comments · <?= (int)$r['witness_count'] ?> witnesses</span></td>
      <td><span class="pill <?= h($r['status']) ?>"><?= h($r['status']) ?></span><br><span class="muted">published as <?= h($r['base_status'] ?? $r['status']) ?></span></td>
      <td><?= h(number_format((float)$r['true_weight'], 1)) ?> / <?= h(number_format((float)$r['false_weight'], 1)) ?></td>
      <td><?php foreach ($corr as $field => $a): ?>
            <?= h($field) ?>: <?= h(jdv_correction_text($field, $a['value'] ?? [])) ?>
            <span class="muted">(<?= !empty($a['by_admin']) ? 'editor' : h($a['support'] ?? '') ?>)</span><br>
          <?php endforeach; ?></td>
      <td>
        <?php if ($r['override_status']): ?>
          <span class="pill">set to <?= h($r['override_status']) ?></span> <span class="muted">by <?= h($r['override_by']) ?> <?= h($r['override_at']) ?></span>
          <?php if ($r['override_note']): ?><br><span class="muted"><?= h($r['override_note']) ?></span><?php endif; ?>
        <?php endif; ?>
        <form method="post" class="toolbar">
          <?= jdv_csrf_field() ?><input type="hidden" name="id" value="<?= (int)$r['id'] ?>">
          <select name="status">
            <option value="verified">Verified</option><option value="disputed">Disputed</option>
            <option value="pending">Pending</option><option value="removed">Remove from the app</option>
            <?php if ($r['override_status']): ?><option value="clear">Clear override</option><?php endif; ?>
          </select>
          <input type="text" name="note" placeholder="Note (why)" maxlength="500">
          <button class="btn">Set</button>
        </form>
      </td>
    </tr>
  <?php endforeach; ?>
  <?php if (!$rows): ?><tr><td colspan="5" class="muted">Nothing here.</td></tr><?php endif; ?>
</table>
<?= $q === '' ? jdv_pager($offset, count($rows)) : '' ?>
<?php jdv_admin_foot();
