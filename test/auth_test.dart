import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/main.dart';
import 'package:jadavil/pages/account.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/sync_service.dart';

final _token = 'a' * 64;

Map<String, Object?> _user({String? alias, bool visible = true, int points = 12}) => {
      'id': 7,
      'email': 'reader@example.com',
      'display_name': 'Reader One',
      'alias': alias,
      'has_google': true,
      'has_apple': false,
      'points': points,
      'rank': visible ? 3 : null,
      'leaderboard_visible': visible,
      'fatimid_access': 'none',
    };

void main() {
  late List<({Map<String, dynamic> body, Map<String, String> headers})> requests;
  late Map<String, Object?> serverUser;
  int meStatus = 200;

  http.Response ok(Map<String, Object?> body) => http.Response(
      jsonEncode({'ok': true, ...body}), 200,
      headers: {'content-type': 'application/json; charset=utf-8'});

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await CalendarService.instance.load();
    DBHelper.instance.useMemoryForTest();
    AuthService.instance.resetForTest();
    AuthService.instance.googleIdTokenOverride = () async => 'google-id-token';
    requests = [];
    serverUser = _user();
    meStatus = 200;
    SyncService.instance.apiKeyOverride = 'test-key';
    SyncService.instance.client = MockClient((req) async {
      final body = (jsonDecode(req.body) as Map).cast<String, dynamic>();
      requests.add((body: body, headers: req.headers));
      switch (body['op']) {
        case 'authGoogle':
          expect(body['idToken'], 'google-id-token');
          return ok({'token': _token, 'user': serverUser});
        case 'me':
          if (meStatus != 200) {
            return http.Response(jsonEncode({'ok': false, 'error': 'unauthorized'}), meStatus);
          }
          return ok({'user': serverUser});
        case 'updateProfile':
          serverUser = _user(
            alias: body.containsKey('alias') ? body['alias'] as String? : serverUser['alias'] as String?,
            visible: body['leaderboard_visible'] as bool? ?? serverUser['leaderboard_visible'] as bool,
          );
          return ok({'user': serverUser});
        case 'signOut':
          return ok({});
        case 'today':
          return ok({'total': 0, 'events': [], 'cursor': 'c|0'});
      }
      return http.Response(jsonEncode({'ok': false, 'error': 'op'}), 400);
    });
  });

  tearDown(() {
    SyncService.instance.apiKeyOverride = null;
    AuthService.instance.resetForTest();
  });

  test('Google sign-in stores the session and later ops carry the token', () async {
    await AuthService.instance.signInWithGoogle();
    final auth = AuthService.instance;
    expect(auth.signedIn, isTrue);
    expect(auth.user!.points, 12);
    expect(auth.user!.publicName, 'Reader One');
    // The auth op itself sends no token.
    expect(requests.single.headers.containsKey('X-Auth-Token'), isFalse);

    await auth.refreshUser();
    final me = requests.last;
    expect(me.body['op'], 'me');
    // Both headers: msbhorizons strips Authorization.
    expect(me.headers['X-Auth-Token'], _token);
    expect(me.headers['Authorization'], 'Bearer $_token');

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('auth_token_v1'), _token);
    expect(prefs.getString('auth_user_v1'), contains('Reader One'));
  });

  test('cancelled sign-in sends nothing', () async {
    AuthService.instance.googleIdTokenOverride = () async => null;
    await AuthService.instance.signInWithGoogle();
    expect(AuthService.instance.signedIn, isFalse);
    expect(requests, isEmpty);
  });

  test('boot restores offline, keeps the session on network errors, drops it on 401', () async {
    SharedPreferences.setMockInitialValues({
      'auth_token_v1': _token,
      'auth_user_v1': jsonEncode(_user(points: 5)),
    });
    final real = SyncService.instance.client;
    SyncService.instance.client = MockClient((_) async => throw http.ClientException('offline'));
    await AuthService.instance.load();
    await pumpEventQueue();
    expect(AuthService.instance.signedIn, isTrue);
    expect(AuthService.instance.user!.points, 5);

    SyncService.instance.client = real;
    await AuthService.instance.refreshUser();
    expect(AuthService.instance.user!.points, 12, reason: 'me refreshed points');

    meStatus = 401;
    await AuthService.instance.refreshUser();
    expect(AuthService.instance.signedIn, isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('auth_token_v1'), isNull);
  });

  test('alias rules match the server', () {
    expect(AccountPageRules.validateAlias(''), isNull);
    expect(AccountPageRules.validateAlias('  Kaatib   of Surat '), isNull);
    expect(AccountPageRules.validateAlias('x'), isNotNull);
    expect(AccountPageRules.validateAlias('a' * 41), isNotNull);
    expect(AccountPageRules.validateAlias('<b>'), isNotNull);
  });

  testWidgets('drawer sign-in, account page alias + visibility, sign out', (tester) async {
    await tester.pumpWidget(const JadavilApp(showOnboarding: false));
    await tester.tap(find.byTooltip('Open navigation menu'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.widgetWithText(ListTile, 'Sign in'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'Sign in'));
    await tester.pumpAndSettle();
    expect(find.text('Continue with Google'), findsOneWidget);
    await tester.tap(find.text('Continue with Google'));
    await tester.pumpAndSettle();
    // Back on the shell, signed in.
    expect(find.text('Jadavil · Today'), findsOneWidget);

    await tester.tap(find.byTooltip('Open navigation menu'));
    await tester.pumpAndSettle();
    expect(find.text('12 pts'), findsOneWidget);
    await tester.ensureVisible(find.widgetWithText(ListTile, 'Account'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'Account'));
    await tester.pumpAndSettle();
    expect(find.text('#3'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('alias')), 'Kaatib of Surat');
    await tester.tap(find.text('Save alias'));
    await tester.pumpAndSettle();
    expect(requests.last.body, {'op': 'updateProfile', 'alias': 'Kaatib of Surat'});
    expect(find.text('Kaatib of Surat'), findsWidgets);

    await tester.ensureVisible(find.byType(Switch));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(requests.last.body['leaderboard_visible'], isFalse);
    expect(find.text('Hidden'), findsOneWidget);

    // The save snackbar sits over the bottom of the page.
    ScaffoldMessenger.of(tester.element(find.byType(AccountPage))).clearSnackBars();
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Sign out'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();
    expect(requests.any((r) => r.body['op'] == 'signOut'), isTrue);
    expect(AuthService.instance.signedIn, isFalse);
    await tester.tap(find.byTooltip('Open navigation menu'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, 'Sign in'), findsOneWidget);
  });
}
