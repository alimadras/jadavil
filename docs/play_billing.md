# Google Play Billing setup

Support purchases ("Support Jadavil": Ink $1, Quill $5, Manuscript $20) go
through Google Play. The app never decides that a payment is good: it sends
the purchase token to `jadavil_api.php`, which checks it with Google's Play
Developer API before awarding points. Refunds and chargebacks take the
points back (daily *Play refunds* workflow, or *Support* in the admin).

## 1. Play Console: the products

1. The app must be uploaded at least once (an internal testing release is enough) before in-app products can be created.
2. *Monetize → Products → In-app products → Create product*, three times. **Product ids must be exactly the tier ids**, priced in USD (Play converts for other countries):

   | Product id | Name | Price |
   |---|---|---|
   | `support_1` | Ink | 1.00 USD |
   | `support_5` | Quill | 5.00 USD |
   | `support_20` | Manuscript | 20.00 USD |

   Activate each. They are consumables: the app consumes each purchase, so a reader can support again.
3. Points per tier are fixed on the server (`SUPPORT_TIERS` in `_jadavil_support.php`). The price the reader sees is the store's, in their currency.

## 2. Google Cloud: a service account the server uses

1. In Google Cloud (the project linked to Play Console, or any project): *IAM & Admin → Service accounts → Create*, e.g. `jadavil-billing`. No roles needed in Cloud.
2. *APIs & Services → Library*: enable **Google Play Android Developer API**.
3. On the service account: *Keys → Add key → JSON*. Keep the downloaded file private.
4. Play Console → *Users and permissions → Invite new users*: the service account's email, with app permission for Jadavil: **View financial data** and **Manage orders and subscriptions**. It can take up to a day to start working.

## 3. Server config (`horizons/admin/db_config.php`)

Paste the JSON key's contents into db_config.php (never upload the .json file to the site: only db_config.php is protected):

```php
$JADAVIL_SUPPORT_MODE = 'play';
$JADAVIL_PLAY_PACKAGE = 'com.musaaid.jadavil';
$JADAVIL_PLAY_SERVICE_ACCOUNT_JSON = <<<'JSON'
{ ...the whole key file... }
JSON;
```

Run migration 10 (`jadavil_migrations.sql`). Then `adminCheck` should show `"support_mode": "play", "play_ready": true`. Until the service account parses, the mode stays `off` and the app says *Support opens soon*.

## 4. Testing before launch

- Play Console → *Settings → License testing*: add your Google account. Its purchases are free test purchases.
- Test purchases are refused (`play_test`, no points) unless `$JADAVIL_PLAY_ALLOW_TEST = true;`. Turn it on only while testing, then off.
- Install the app from the Play testing track (a sideloaded APK cannot buy), open *Support Jadavil*, buy Ink. The admin *Support* page lists it with a `test` badge.
- Refund it in Play Console (*Order management*), then *Check Play refunds* on the admin *Support* page: the points go back.

## 5. Refunds

The **Play refunds** workflow (`.github/workflows/play-refunds.yml`) runs daily and calls the admin op `playRefunds` with the repo secrets `JADAVIL_API_KEY` / `JADAVIL_ADMIN_TOKEN` (already set for the seed). It reads Play's voided purchases for the last 30 days and takes back each refunded purchase's points once. It passes quietly while Play is not configured.

## What the server checks for each purchase

- the token is real for that product (`purchases.products.get`), purchase state *purchased* (pending → retried later, cancelled → refused);
- the purchase's account tag (`obfuscatedExternalAccountId`, set by the app from `supportInfo.account_tag`) matches the reader;
- a token pays once (`jdv_play_purchases.token_hash`), and only to the reader who bought it;
- test purchases only with `$JADAVIL_PLAY_ALLOW_TEST`.

The app keeps each receipt on the phone until the server has answered for it, so a closed app or a dropped connection never loses a payment, and a retry never pays twice.
