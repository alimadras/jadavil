# Server deploy (msbhorizons)

The repo cannot reach the server; deploying is a copy + one SQL run + a
config paste, done by hand.

1. `python3 -I tools/deploy/bundle.py --out ~/jadavil-deploy --new-keys`
   (drop `--new-keys` on later deploys: the keys stay the same).
   It writes `jadavil-server-<sha>.zip`, and with `--new-keys`
   `db_config.jadavil.php` + `keys.env` (mode 600, outside the repo).
2. Put the `keys.env` values in the GitHub secrets `JADAVIL_API_KEY` and
   `JADAVIL_ADMIN_TOKEN` (`gh secret set -f keys.env`). The release APK
   bakes in the same `JADAVIL_API_KEY`.
3. Follow `DEPLOY.txt` inside the zip: copy the PHP files, run
   `jadavil_migrations.sql`, append `db_config.jadavil.php` to
   `horizons/admin/db_config.php`.
4. `adminCheck` (step 4 of DEPLOY.txt, or `python3 -I tools/wiki_seed/promote.py --check`
   with the two env vars) must answer `ok` with every table `true`.
   `unauthorized` with the right token means the web server drops the
   `Authorization` header: add `CGIPassAuth On` to `horizons/.htaccess`.
5. Actions → **Wikipedia seed** with `01-01`..`12-31`, `wikidata`, `upload`
   and `promote` ticked. It checks the server first, re-maps from the cached
   responses, uploads about 148k candidates in batches of 200, then
   publishes those with a place and confidence ≥ 0.7. Re-running is safe:
   unchanged rows are no-ops and reviewed/published rows are never
   overwritten.
