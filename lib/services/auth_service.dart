import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';

import 'package:jadavil/services/engagement_service.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/services/timeline_service.dart';

/// The signed-in user, as the server's `jdv_user_public()` returns it.
/// Never carries provider subjects; points are server-awarded only.
class AuthUser {
  const AuthUser({
    required this.id,
    this.email,
    this.displayName,
    this.alias,
    this.shownAs,
    this.hasGoogle = false,
    this.hasApple = false,
    this.points = 0,
    this.rank,
    this.leaderboardVisible = true,
    this.fatimidAccess = 'none',
    this.guest = false,
  });

  final int id;
  final String? email;
  final String? displayName;

  /// Public name on the leaderboard; null means use [displayName].
  final String? alias;

  /// What other readers see (server `public_name`: the alias, else "First L.").
  final String? shownAs;
  final bool hasGoogle;
  final bool hasApple;
  final int points;

  /// 1-based leaderboard rank, null when hidden from the board.
  final int? rank;
  final bool leaderboardVisible;

  /// none | pending | approved | rejected (Phase 8).
  final String fatimidAccess;

  /// A guest account on this phone (no Google / Apple yet): off the
  /// leaderboard, no Fatimid request or support, light votes. Linking Google
  /// keeps the points.
  final bool guest;

  /// What the app shows for this user.
  String get publicName {
    for (final s in [alias, displayName, email?.split('@').first]) {
      if (s != null && s.trim().isNotEmpty) return s.trim();
    }
    return guest ? 'Guest' : 'Reader';
  }

  factory AuthUser.fromJson(Map<String, Object?> j) => AuthUser(
        id: (j['id'] as num).toInt(),
        email: j['email'] as String?,
        displayName: j['display_name'] as String?,
        alias: j['alias'] as String?,
        shownAs: j['public_name'] as String?,
        hasGoogle: j['has_google'] == true,
        hasApple: j['has_apple'] == true,
        points: (j['points'] as num?)?.toInt() ?? 0,
        rank: (j['rank'] as num?)?.toInt(),
        leaderboardVisible: j['leaderboard_visible'] != false,
        fatimidAccess: j['fatimid_access'] as String? ?? 'none',
        guest: j['guest'] == true,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'email': email,
        'display_name': displayName,
        'alias': alias,
        'public_name': shownAs,
        'has_google': hasGoogle,
        'has_apple': hasApple,
        'points': points,
        'rank': rank,
        'leaderboard_visible': leaderboardVisible,
        'fatimid_access': fatimidAccess,
        'guest': guest,
      };
}

/// Owns the opaque 64-hex token and the signed-in user. Same flow as
/// Lisanish's AuthService (and the same server `users` / `auth_tokens`), but
/// every request goes through [SyncService.call]; this class only keeps state.
///
/// Browsing needs no account. Signing in is what lets engagements earn points.
///
/// Persistence: the token under [_kTokenKey] and the last user row under
/// [_kUserKey], so an offline boot still shows who is signed in. Only a 401
/// from `me` signs the user out; a network failure keeps the session.
class AuthService extends ChangeNotifier {
  AuthService._() {
    SyncService.instance.tokenProvider = () => _token;
  }
  static final AuthService instance = AuthService._();

  static const _kGoogleWebClientId =
      String.fromEnvironment('GOOGLE_OAUTH_CLIENT_ID', defaultValue: '');
  static const _kAppleServiceId =
      String.fromEnvironment('APPLE_SERVICE_ID', defaultValue: '');
  static const _kTokenKey = 'auth_token_v1';
  static const _kUserKey = 'auth_user_v1';

  /// The guest account's device secret (only its hash is on the server).
  /// Kept across sign-out, so "Continue as a guest" returns the same guest.
  static const _kGuestKey = 'guest_secret_v1';

  String? _token;
  AuthUser? _user;

  String? get token => _token;
  AuthUser? get user => _user;
  bool get signedIn => _token != null && _user != null;
  bool get isGuest => _user?.guest == true;

  /// Set by a Google / Apple sign-in from a guest account whose identity
  /// already had an account: the guest's points stayed with the guest.
  int? guestPointsLeft;

  /// Test hooks: stand-ins for the platform sign-in sheets. Each returns an
  /// ID token (null = the user cancelled).
  @visibleForTesting
  Future<String?> Function()? googleIdTokenOverride;
  @visibleForTesting
  Future<({String idToken, String? name})?> Function()? appleCredentialOverride;

  /// Boot: restore the session, then refresh it from `me` without blocking.
  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString(_kTokenKey);
    if (token == null || token.isEmpty) return;
    _token = token;
    final cached = prefs.getString(_kUserKey);
    if (cached != null) {
      try {
        _user = AuthUser.fromJson((jsonDecode(cached) as Map).cast<String, Object?>());
      } catch (_) {}
    }
    notifyListeners();
    unawaited(refreshUser().then((_) => EngagementService.instance.drain()));
  }

  /// Re-read the user row (points, rank, access). A 401 means the token was
  /// revoked: sign out locally. Anything else keeps the current state.
  Future<void> refreshUser() async {
    if (_token == null || !SyncService.instance.isConfigured) return;
    try {
      final body = await SyncService.instance.call({'op': 'me'});
      await _setUser(body['user']);
    } on ApiException catch (e) {
      if (e.status == 401) await _clear();
    } catch (_) {}
  }

  Future<void> signInWithGoogle() async {
    final String? idToken;
    if (googleIdTokenOverride != null) {
      idToken = await googleIdTokenOverride!();
    } else {
      if (_kGoogleWebClientId.isEmpty) {
        throw StateError('Google sign-in is not set up in this build '
            '(GOOGLE_OAUTH_CLIENT_ID).');
      }
      // serverClientId makes Google audience the ID token to our Web client
      // id, which is what the server accepts ($JADAVIL_GOOGLE_OAUTH_CLIENT_IDS).
      final signIn = GoogleSignIn(
        scopes: const ['email'],
        serverClientId: kIsWeb ? null : _kGoogleWebClientId,
        clientId: kIsWeb ? _kGoogleWebClientId : null,
      );
      final account = await signIn.signIn();
      if (account == null) return; // cancelled
      idToken = (await account.authentication).idToken;
      if (idToken == null) throw StateError('Google returned no ID token');
    }
    if (idToken == null) return;
    await _authWith({'op': 'authGoogle', 'idToken': idToken});
  }

  /// A guest account for this phone: no Google needed. The same secret
  /// signs the same guest in again; uninstalling the app loses it.
  Future<void> signInAsGuest() async {
    final prefs = await SharedPreferences.getInstance();
    var secret = prefs.getString(_kGuestKey);
    if (secret == null) {
      final r = Random.secure();
      secret = base64Url
          .encode(List<int>.generate(32, (_) => r.nextInt(256)))
          .replaceAll('=', '');
      await prefs.setString(_kGuestKey, secret);
    }
    try {
      await _authWith({'op': 'authGuest', 'secret': secret});
    } on ApiException catch (e) {
      if (e.error == 'guest_linked') {
        await prefs.remove(_kGuestKey);
        throw StateError('This guest account was linked to Google or Apple: '
            'sign in with that instead.');
      }
      rethrow;
    }
  }

  Future<void> signInWithApple() async {
    ({String idToken, String? name})? cred;
    if (appleCredentialOverride != null) {
      cred = await appleCredentialOverride!();
    } else {
      final c = await SignInWithApple.getAppleIDCredential(
        scopes: const [
          AppleIDAuthorizationScopes.email,
          AppleIDAuthorizationScopes.fullName,
        ],
        webAuthenticationOptions: _kAppleServiceId.isEmpty
            ? null
            : WebAuthenticationOptions(
                clientId: _kAppleServiceId,
                redirectUri: Uri.parse(
                    'https://msbhorizons.com/horizons/apple_callback.php'),
              ),
      );
      final idToken = c.identityToken;
      if (idToken == null) throw StateError('Apple returned no identity token');
      final name = [c.givenName, c.familyName]
          .whereType<String>()
          .where((s) => s.isNotEmpty)
          .join(' ');
      cred = (idToken: idToken, name: name.isEmpty ? null : name);
    }
    if (cred == null) return;
    await _authWith({
      'op': 'authApple',
      'idToken': cred.idToken,
      if (cred.name != null) 'name': cred.name,
    });
  }

  /// Alias (null or '' clears it) and leaderboard visibility.
  Future<void> updateProfile({String? alias, bool? leaderboardVisible, bool clearAlias = false}) async {
    final body = await SyncService.instance.call({
      'op': 'updateProfile',
      if (alias != null || clearAlias) 'alias': clearAlias ? null : alias,
      if (leaderboardVisible != null) 'leaderboard_visible': leaderboardVisible,
    });
    await _setUser(body['user']);
  }

  /// The user row an op answered with (e.g. `engage`): new points / rank.
  Future<void> applyServerUser(Object? raw) => _setUser(raw);

  Future<void> signOut() async {
    // Send queued engagements while the token still works, then forget them.
    await EngagementService.instance.forgetReader();
    if (_token != null) {
      try {
        await SyncService.instance.call({'op': 'signOut'});
      } catch (_) {}
    }
    if (googleIdTokenOverride == null) {
      try {
        await GoogleSignIn().signOut();
      } catch (_) {}
    }
    await _clear();
  }

  Future<void> _authWith(Map<String, Object?> payload) async {
    if (!SyncService.instance.isConfigured) {
      throw StateError('This build has no server key (JADAVIL_API_KEY).');
    }
    // No stale token on an auth op, except a guest's: Google / Apple then
    // link to the guest account, so its points carry over.
    final linking = isGuest && payload['op'] != 'authGuest';
    final body = await SyncService.instance.call(payload, token: linking ? null : '');
    final token = body['token'];
    if (token is! String || token.length != 64 || body['user'] is! Map) {
      throw StateError('Sign-in answer had no token');
    }
    _token = token;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kTokenKey, token);
    if (linking) {
      final prefs0 = await SharedPreferences.getInstance();
      if (body['linked'] == true) await prefs0.remove(_kGuestKey);
      final left = body['guest_left'];
      guestPointsLeft = left is Map ? (left['points'] as num?)?.toInt() : null;
    }
    await _setUser(body['user']);
    unawaited(EngagementService.instance.drain());
  }

  Future<void> _setUser(Object? raw) async {
    if (raw is! Map) return;
    final user = AuthUser.fromJson(raw.cast<String, Object?>());
    final had = fatimidApproved;
    _user = user;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kUserKey, jsonEncode(user.toJson()));
    await _sectionsChanged(had);
    notifyListeners();
  }

  /// Whether the reader may read the gated Fatimid section (the server
  /// decides; this only drives the drawer and the local cache).
  bool get fatimidApproved => _user?.fatimidAccess == 'approved';

  /// Access granted: re-fetch days so their gated rows arrive. Access ended
  /// (revoked, withdrawn, signed out): delete the cached gated rows too, as
  /// the server stops sending them and would never tombstone them.
  Future<void> _sectionsChanged(bool had) async {
    final has = fatimidApproved;
    if (had == has) return;
    await DBHelper.instance.resetSections(purge: has ? null : 'fatimid');
    TimelineService.instance.clear();
  }

  Future<void> _clear() async {
    final had = fatimidApproved;
    _token = null;
    _user = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kTokenKey);
    await prefs.remove(_kUserKey);
    await _sectionsChanged(had);
    notifyListeners();
  }

  /// Test hook: forget everything without touching the server.
  @visibleForTesting
  void resetForTest() {
    _token = null;
    _user = null;
    googleIdTokenOverride = null;
    appleCredentialOverride = null;
  }
}
