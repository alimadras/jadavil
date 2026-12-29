<?php
// Jadavil admin: requests for the gated Fatimid history section.
// The editor checks each ITS ID (and Jamea TR number) by hand, outside the
// app, then approves or rejects. This is the only page that decrypts them;
// it sends no-store, and the numbers stay folded until clicked.
declare(strict_types=1);
require_once __DIR__ . '/_jadavil_admin.php';
require_once __DIR__ . '/_jadavil_admin_layout.php';

$actor = jdv_admin_actor();
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    jdv_csrf_check();
    $action = (string)($_POST['action'] ?? '');
    $n = jdv_access_decide($actor, $action, jdv_post_ids(), (string)($_POST['note'] ?? ''));
    $done = ['approve' => 'Approved', 'reject' => 'Rejected', 'revoke' => 'Revoked'][$action] ?? 'Changed';
    jdv_flash($n > 0 ? 'ok' : 'err', "$done $n request(s).");
    jdv_redirect('jadavil_access.php');
}
$status = (string)($_GET['status'] ?? 'pending');
if (!in_array($status, ACCESS_STATUSES, true)) $status = 'pending';
$offset = max(0, (int)($_GET['o'] ?? 0));
$counts = jdv_access_counts();
$rows = jdv_access_admin_list($status, ADMIN_PAGE, $offset);
jdv_admin_head('Fatimid access', 'access');
?>
<h2>Fatimid history access</h2>
<?php if (jdv_access_key() === null): ?>
  <div class="flash err">$JADAVIL_ACCESS_KEY is not set in db_config.php: readers cannot send requests, and stored numbers cannot be read.</div>
<?php endif; ?>
<p class="muted">Check each reader's ITS ID (and TR number for Jamea alumni) by hand before approving. Rejecting or revoking deletes the numbers; the reason you write is shown to the reader.</p>
<div class="toolbar">
  <?php foreach (ACCESS_STATUSES as $s): ?>
    <a class="btn <?= $s === $status ? 'primary' : '' ?>" href="?status=<?= h($s) ?>"><?= h(ucfirst($s)) ?> (<?= (int)$counts[$s] ?>)</a>
  <?php endforeach; ?>
</div>
<form method="post">
  <?= jdv_csrf_field() ?>
  <?php if ($status === 'pending' || $status === 'approved'): ?>
  <div class="toolbar">
    <?php if ($status === 'pending'): ?>
      <button class="btn primary" name="action" value="approve" onclick="return confirm('Approve the selected readers? They will see the Fatimid section.')">Approve selected</button>
      <button class="btn danger" name="action" value="reject" onclick="return confirm('Reject the selected requests? Their numbers will be deleted.')">Reject selected</button>
    <?php else: ?>
      <button class="btn danger" name="action" value="revoke" onclick="return confirm('Revoke access for the selected readers? Their numbers will be deleted.')">Revoke selected</button>
    <?php endif; ?>
    <input type="text" name="note" maxlength="500" placeholder="Reason (shown to the reader when rejecting or revoking)" style="flex:1">
    <label class="muted"><input type="checkbox" onclick="for (const b of document.querySelectorAll('input[name=&quot;ids[]&quot;]')) b.checked = this.checked"> all</label>
  </div>
  <?php endif; ?>
  <table>
    <tr><th></th><th>Reader</th><th>Sent</th><th>ITS ID</th><th>Jamea</th><th>Their note</th><th><?= $status === 'pending' ? '' : 'Decided' ?></th></tr>
    <?php foreach ($rows as $r): ?>
      <tr>
        <td><?php if ($status === 'pending' || $status === 'approved'): ?><input type="checkbox" name="ids[]" value="<?= (int)$r['id'] ?>"><?php endif; ?></td>
        <td><a href="jadavil_readers.php?id=<?= (int)$r['user_id'] ?>"><?= h($r['display_name'] ?: '(no name)') ?></a>
          <?= $r['alias'] ? '<span class="muted">(' . h($r['alias']) . ')</span>' : '' ?><br><span class="muted"><?= h($r['email']) ?> · <?= (int)$r['points'] ?> pts</span></td>
        <td class="muted"><?= h($r['submitted_at']) ?></td>
        <td><?php if ($r['its'] !== null): ?>
              <details><summary>show</summary><code><?= h($r['its']) ?></code></details>
              <?php if ((int)$r['shared_its'] > 0): ?><span class="pill disputed">also on <?= (int)$r['shared_its'] ?> other account(s)</span><?php endif; ?>
            <?php elseif ($r['undecryptable']): ?><span class="pill disputed">cannot decrypt (key changed?)</span>
            <?php else: ?><span class="muted">deleted</span><?php endif; ?></td>
        <td><?php if ((int)$r['alumnus'] === 1): ?>alumnus
              <?php if ($r['tr'] !== null): ?><details><summary>TR no.</summary><code><?= h($r['tr']) ?></code></details><?php endif; ?>
            <?php else: ?><span class="muted">no</span><?php endif; ?></td>
        <td><?= h((string)$r['note']) ?></td>
        <td class="muted"><?php if ($r['reviewed_at']): ?><?= h($r['reviewed_at']) ?> by <?= h($r['reviewed_by']) ?><?= $r['admin_note'] ? '<br>“' . h($r['admin_note']) . '”' : '' ?><?php endif; ?></td>
      </tr>
    <?php endforeach; ?>
    <?php if (!$rows): ?><tr><td colspan="7" class="muted">No <?= h($status) ?> requests.</td></tr><?php endif; ?>
  </table>
</form>
<?= jdv_pager($offset, count($rows), (int)$counts[$status]) ?>
<?php jdv_admin_foot();
