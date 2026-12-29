import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/pages/account.dart';
import 'package:jadavil/pages/sign_in.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/engagement_service.dart';
import 'package:jadavil/services/sync_service.dart';

final _guestToken = 'b' * 64;
final _googleToken = 'c' * 64;

Map<String, Object?> _user({required bool guest, int points = 7, int id = 40}) => {
      'id': id,
      'email': guest ? null : 'reader@example.com',
      'display_name': guest ? null : 'Reader One',
      'alias': null,
      'public_name': guest ? 'Reader' : 'Reader O.',
      'has_google': !guest,
      'has_apple': false,
      'points': points,
      'rank': guest ? null : 4,
      'leaderboard_visible': !guest,
      'fatimid_access': 'none',
      'guest': guest,
    };

void main() {
  late List<({Map<String, dynamic> body, Map<String, String> headers})> requests;
  late Map<String, Object?> googleAnswer;
  int guestStatus = 200;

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
    guestStatus = 200;
    googleAnswer = {'token': _googleToken, 'user': _user(guest: false), 'linked': true};
    SyncService.instance.apiKeyOverride = 'test-key';
    SyncService.instance.client = MockClient((req) async {
      final body = (jsonDecode(req.body) as Map).cast<String, dynamic>();
      requests.add((body: body, headers: req.headers));
      switch (body['op']) {
        case 'authGuest':
          if (guestStatus != 200) {
            return http.Response(jsonEncode({'ok': false, 'error': 'guest_linked'}), guestStatus);
          }
          return ok({'token': _guestToken, 'user': _user(guest: true)});
        case 'authGoogle':
          return ok(googleAnswer);
        case 'me':
          return ok({'user': _user(guest: AuthService.instance.isGuest)});
        case 'engage':
          return ok({'results': [], 'points_awarded': 0});
      }
      return http.Response(jsonEncode({'ok': false, 'error': 'op'}), 400);
    });
  });

  tearDown(() {
    SyncService.instance.apiKeyOverride = null;
    AuthService.instance.resetForTest();
  });

  test('a guest keeps one device secret and signs in without a token', () async {
    await AuthService.instance.signInAsGuest();
    final auth = AuthService.instance;
    expect(auth.signedIn, isTrue);
    expect(auth.isGuest, isTrue);
    expect(auth.user!.publicName, 'Guest');
    final first = requests.single;
    expect(first.body['op'], 'authGuest');
    expect(first.headers.containsKey('X-Auth-Token'), isFalse);
    final secret = first.body['secret'] as String;
    expect(RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(secret), isTrue, reason: secret);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('guest_secret_v1'), secret);

    // Signing out and back in as a guest uses the same secret.
    await auth.signOut();
    await auth.signInAsGuest();
    expect(requests.last.body['secret'], secret);
  });

  test('Google from a guest links that account and forgets the secret', () async {
    await AuthService.instance.signInAsGuest();
    await EngagementService.instance.drain();
    await AuthService.instance.signInWithGoogle();
    final link = requests.lastWhere((r) => r.body['op'] == 'authGoogle');
    expect(link.headers['X-Auth-Token'], _guestToken, reason: 'the guest token goes along');
    final auth = AuthService.instance;
    expect(auth.isGuest, isFalse);
    expect(auth.token, _googleToken);
    expect(auth.guestPointsLeft, isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('guest_secret_v1'), isNull);
  });

  test('an existing Google account leaves the guest points behind', () async {
    googleAnswer = {
      'token': _googleToken,
      'user': _user(guest: false, id: 2, points: 300),
      'guest_left': {'points': 7},
    };
    await AuthService.instance.signInAsGuest();
    await EngagementService.instance.drain();
    await AuthService.instance.signInWithGoogle();
    expect(AuthService.instance.user!.id, 2);
    expect(AuthService.instance.guestPointsLeft, 7);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('guest_secret_v1'), isNotNull, reason: 'the guest still exists');
  });

  test('a linked guest secret is dropped with a clear message', () async {
    guestStatus = 409;
    await expectLater(AuthService.instance.signInAsGuest(), throwsA(isA<StateError>()));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('guest_secret_v1'), isNull);
    expect(AuthService.instance.signedIn, isFalse);
  });

  testWidgets('sign-in page offers a guest, the account page offers linking', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => Navigator.of(context)
                  .push(MaterialPageRoute<void>(builder: (_) => const SignInPage())),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final guest = find.byKey(const ValueKey('sign_in_guest'));
    await tester.ensureVisible(guest);
    await tester.tap(guest);
    await tester.pumpAndSettle();
    expect(AuthService.instance.isGuest, isTrue);
    expect(find.byType(SignInPage), findsNothing, reason: 'the page closes once in');
    await tester.runAsync(() => EngagementService.instance.drain());

    await tester.pumpWidget(const MaterialApp(home: AccountPage()));
    await tester.pumpAndSettle();
    expect(find.text('Guest on this phone'), findsOneWidget);
    expect(find.byKey(const ValueKey('guest_card')), findsOneWidget);
    final sw = tester.widget<SwitchListTile>(find.byType(SwitchListTile));
    expect(sw.onChanged, isNull, reason: 'guests stay off the leaderboard');
    await tester.tap(find.byKey(const ValueKey('link_account')));
    await tester.pumpAndSettle();
    expect(find.text('Link an account'), findsOneWidget);
    expect(find.byKey(const ValueKey('sign_in_guest')), findsNothing);
  });
}
