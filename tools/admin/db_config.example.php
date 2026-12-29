<?php
// Copy to db_config.php on the server (horizons/admin/db_config.php) and
// fill in. db_config.php is gitignored and shared with Lisanish: add the
// Jadavil block to the existing file rather than replacing it.

// Database (already present for Lisanish).
$DB_HOST = 'localhost';
$DB_USER = '...';
$DB_PASS = '...';
$DB_NAME = '...';

// ---- Jadavil -------------------------------------------------------------

// App-level key. The app sends it as X-Api-Key (--dart-define=JADAVIL_API_KEY).
// Generate: php -r 'echo bin2hex(random_bytes(24)), "\n";'
$JADAVIL_API_KEY = '';

// Service token for the seed tools (tools/wiki_seed --upload, document parser).
// Sent as "Authorization: Bearer <token>"; grants admin ops only.
// Must be 64 hex chars: php -r 'echo bin2hex(random_bytes(32)), "\n";'
// Store the same value as the JADAVIL_ADMIN_TOKEN repo secret.
$JADAVIL_SEED_TOKEN = '';

// Signed-in users (users.id) allowed to run admin ops from the app/admin pages.
$JADAVIL_ADMIN_USER_IDS = [];

// Sign-in (Phase 3, see docs/oauth_setup.md). Accepted `aud` values.
// Google: the Web client id the app is built with (GOOGLE_OAUTH_CLIENT_ID),
// plus the iOS client id. Unset = reuse Lisanish's $GOOGLE_OAUTH_CLIENT_IDS
// (fine when both apps share one Google Cloud project's Web client).
// $JADAVIL_GOOGLE_OAUTH_CLIENT_IDS = ['<web-client-id>.apps.googleusercontent.com'];
// Apple: the bundle id, plus a Services ID if you set one up for web/Android.
$JADAVIL_APPLE_OAUTH_CLIENT_IDS = ['com.musaaid.jadavil'];

// Admin pages (horizons/admin/jadavil.php). They refuse to run unless the
// web server checked the admin password (.htaccess). If the password prompt
// appears but the page still says Forbidden, PHP cannot see the user on
// this host: then set this to true.
// $JADAVIL_ADMIN_TRUST_HTACCESS = true;

// Support purchases (Phase 6). 'off' (default): no purchases. 'mock': test
// purchases that move no money but award real points; use only while
// testing, never on a public build.
// $JADAVIL_SUPPORT_MODE = 'mock';
//
// Google Play Billing (Phase 9): 'play' verifies every purchase token with
// Google before awarding points (stays 'off' until the service account
// below parses). See docs/play_billing.md.
// $JADAVIL_SUPPORT_MODE = 'play';
// $JADAVIL_PLAY_PACKAGE = 'com.musaaid.jadavil';
// Paste the service account's JSON key between the markers. Keep it here
// (db_config.php is denied by .htaccess), never as a .json file on the site.
// $JADAVIL_PLAY_SERVICE_ACCOUNT_JSON = <<<'JSON'
// { "type": "service_account", "client_email": "...", "private_key": "-----BEGIN PRIVATE KEY-----\n...", ... }
// JSON;
// License-tester purchases (no money) earn points only with this on; leave it off in production.
// $JADAVIL_PLAY_ALLOW_TEST = false;

// Fatimid section: key that encrypts ITS IDs and Jamea TR numbers in
// jdv_access_requests (64 hex = 32 bytes). Generate once:
//   php -r 'echo bin2hex(random_bytes(32)), "\n";'
// Keep a copy somewhere safe: without it the stored numbers cannot be read.
// Never change it while requests are waiting. Requests are refused until it is set.
$JADAVIL_ACCESS_KEY = '';
