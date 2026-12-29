<?php
// Jadavil admin: reported comments and testimonies.
declare(strict_types=1);
require_once __DIR__ . '/_jadavil_admin.php';
require_once __DIR__ . '/_jadavil_admin_layout.php';

$actor = jdv_admin_actor();
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    jdv_csrf_check();
    $action = (string)($_POST['action'] ?? '');
    $n = jdv_admin_report_action($actor, $action, jdv_post_ids());
    $verb = ['restore' => 'Restored', 'hide' => 'Hid', 'hide_clawback' => 'Hid and took points back from'][$action] ?? 'Did';
    jdv_flash($n > 0 ? 'ok' : 'err', "$verb $n.");
    jdv_redirect('jadavil_reports.php');
}
$state = ($_GET['state'] ?? 'open') === 'hidden' ? 'hidden' : 'open';
$offset = max(0, (int)($_GET['o'] ?? 0));
$rows = jdv_admin_reports($state, $offset);
jdv_admin_head('Reports', 'reports');
?>
<h2>Reports</h2>
<div class="toolbar">
  <a class="btn <?= $state === 'open' ? 'primary' : '' ?>" href="?state=open">Open reports</a>
  <a class="btn <?= $state === 'hidden' ? 'primary' : '' ?>" href="?state=hidden">Hidden</a>
  <span class="muted">Readers' reports hide a comment once they weigh <?= h(JDV_RULES['flag']['hide_weight']) ?>.</span>
</div>
<form method="post">
  <?= jdv_csrf_field() ?>
  <div class="toolbar">
    <button class="btn" name="action" value="restore">Restore (clear reports)</button>
    <button class="btn" name="action" value="hide">Hide</button>
    <button class="btn danger" name="action" value="hide_clawback" onclick="return confirm('Hide and take back the points these earned?')">Hide as spam + take points back</button>
  </div>
  <table>
    <tr><th></th><th>Text</th><th>By</th><th>Event</th><th>Reports</th><th>State</th></tr>
    <?php foreach ($rows as $r): ?>
      <tr>
        <td><input type="checkbox" name="ids[]" value="<?= (int)$r['id'] ?>"></td>
        <td><?= $r['kind'] === 'witness' ? '<span class="pill">testimony</span> ' : '' ?><?= nl2br(h($r['body'])) ?><br><span class="muted"><?= h($r['created_at']) ?></span></td>
        <td><?= h(jdv_public_name($r['alias'], $r['display_name'])) ?><br><a class="muted" href="jadavil_readers.php?id=<?= (int)$r['user_id'] ?>">reader <?= (int)$r['user_id'] ?></a></td>
        <td><a href="jadavil_events.php?q=<?= (int)$r['event_id'] ?>"><?= h(mb_strimwidth((string)$r['event_title'], 0, 80, '…')) ?></a></td>
        <td><?= (int)$r['flags'] ?> · weight <?= h($r['flag_weight']) ?><br><span class="muted"><?= h($r['reasons']) ?></span></td>
        <td><span class="pill <?= h($r['status']) ?>"><?= h($r['status']) ?></span></td>
      </tr>
    <?php endforeach; ?>
    <?php if (!$rows): ?><tr><td colspan="6" class="muted">Nothing here.</td></tr><?php endif; ?>
  </table>
</form>
<?= jdv_pager($offset, count($rows)) ?>
<?php jdv_admin_foot();
