# Sign-in setup: Google + Apple

Jadavil shares the Lisanish `users` / `auth_tokens` tables, so one account
works in both apps. The server ops are `authGoogle`, `authApple`, `me`,
`updateProfile` and `signOut` in `tools/jadavil_api.php`
(logic in `tools/admin/_jadavil_auth.php`).

## Without this

Everything except sign-in works: reading Today, the cache, the timeline.
The **Sign in** button reports that Google sign-in is not set up in this build.

## Google (about 30 minutes, free)

Reuse the Google Cloud project Lisanish already uses.

1. **APIs & Services → Credentials**. Note the existing **Web application**
   client id; that is `GOOGLE_OAUTH_CLIENT_ID`. Its ID tokens are what the
   server checks (`aud`).
2. **Create Credentials → OAuth client ID → Android**: package
   `com.musaaid.jadavil` and the SHA-1 of the Jadavil keystore:
   `keytool -list -v -keystore <jadavil.keystore> -alias <alias>`.
   Add a second Android client with the debug keystore's SHA-1
   (`~/.android/debug.keystore`, alias `androiddebugkey`, password `android`)
   for CI debug builds. The Android client id is not used in code: Google
   matches the app by package + SHA-1.
3. **iOS** (when an iOS build exists): an iOS client for bundle id
   `com.musaaid.jadavil`, its reversed id as a URL scheme in `Info.plist`, and
   its client id added to `$JADAVIL_GOOGLE_OAUTH_CLIENT_IDS`.
4. Repo secret **`GOOGLE_OAUTH_CLIENT_ID`** = the Web client id. The release
   workflow already passes it as a `--dart-define`.
5. Server: nothing to add if Lisanish's `$GOOGLE_OAUTH_CLIENT_IDS` already
   holds that Web client id. Otherwise set `$JADAVIL_GOOGLE_OAUTH_CLIENT_IDS`.

## Apple (needs the paid Apple Developer Program)

1. App ID `com.musaaid.jadavil` → enable **Sign in with Apple**; add the
   capability in Xcode.
2. Server: `$JADAVIL_APPLE_OAUTH_CLIENT_IDS = ['com.musaaid.jadavil'];`
3. Web/Android Apple sign-in needs a Services ID and
   `--dart-define=APPLE_SERVICE_ID=...`; the app hides the Apple button on
   Android.

## Checking it

`me` with a token from a real sign-in returns the user; errors name the
step that failed: `google_verify_aud` (wrong client id in the build or the
server list), `google_verify_expired`, `apple_verify_sig`, and
`server_config` with `missing` when the server list is empty.
