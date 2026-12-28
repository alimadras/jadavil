<?php
// Shared DB connection + query helpers for jadavil_api.php and the Jadavil
// admin pages. Deploy to horizons/admin/_jadavil_db.php (the admin
// .htaccess denies direct requests to `_*.php`).
//
// All queries use prepared statements. This and jadavil_api.php are the only
// places that touch mysqli; add helpers here instead of building SQL strings
// in pages.
//
// Config comes from horizons/admin/db_config.php (gitignored, shared with
// Lisanish). Jadavil needs, in addition to the DB credentials:
//   $JADAVIL_API_KEY        app-level key, sent as X-Api-Key
//   $JADAVIL_SEED_TOKEN     64-hex service token for seed tools (bearer)
//   $JADAVIL_ADMIN_USER_IDS users.id values allowed to run admin ops
// See tools/admin/db_config.example.php.

declare(strict_types=1);

require_once __DIR__ . '/db_config.php';

if (!function_exists('db')) {
    function db(): mysqli {
        static $mysqli = null;
        if ($mysqli !== null) return $mysqli;
        global $DB_HOST, $DB_USER, $DB_PASS, $DB_NAME, $DB_PORT, $DB_SOCKET;
        mysqli_report(MYSQLI_REPORT_ERROR | MYSQLI_REPORT_STRICT);
        try {
            // $DB_PORT / $DB_SOCKET are optional (tests, non-default hosts).
            $mysqli = new mysqli($DB_HOST, $DB_USER, $DB_PASS, $DB_NAME,
                isset($DB_PORT) ? (int)$DB_PORT : null, $DB_SOCKET ?? null);
        } catch (mysqli_sql_exception $e) {
            http_response_code(500);
            exit(json_encode(['ok' => false, 'error' => 'db_connect']));
        }
        $mysqli->set_charset('utf8mb4');
        return $mysqli;
    }
}

if (!function_exists('fetch_all')) {
    function fetch_all(mysqli_stmt $stmt): array {
        $stmt->execute();
        $res = $stmt->get_result();
        $rows = $res ? $res->fetch_all(MYSQLI_ASSOC) : [];
        $stmt->close();
        return $rows;
    }
}

if (!function_exists('fetch_one')) {
    function fetch_one(mysqli_stmt $stmt): ?array {
        $rows = fetch_all($stmt);
        return $rows[0] ?? null;
    }
}

/** Bind a dynamic list of params by reference (mysqli needs references). */
function jdv_bind(mysqli_stmt $stmt, string $types, array $values): void {
    $refs = [];
    foreach ($values as $k => $_) $refs[$k] = &$values[$k];
    $stmt->bind_param($types, ...$refs);
}

/** array_is_list() for PHP < 8.1. */
function jdv_is_list(array $a): bool {
    $i = 0;
    foreach ($a as $k => $_) {
        if ($k !== $i++) return false;
    }
    return true;
}
