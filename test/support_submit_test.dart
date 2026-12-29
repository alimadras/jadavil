import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/pages/submit_event.dart';
import 'package:jadavil/pages/support.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/engagement_service.dart';
import 'package:jadavil/services/support_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';

class _CancelProvider implements PurchaseProvider {
  @override
  String get id => 'mock';
  @override
  Future<String?> buy(String tier) async => null;
}

void main() {
  late List<Map<String, dynamic>> requests;
  late String mode;
  late List<Map<String, Object?>> submissions;
  var userPoints = 3;
  var failNext = false;

  http.Response ok(Map<String, Object?> b) => http.Response(jsonEncode({'ok': true, ...b}), 200,
      headers: {'content-type': 'application/json; charset=utf-8'});

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await CalendarService.instance.load();
    DBHelper.instance.useMemoryForTest();
    AuthService.instance.resetForTest();
    SupportService.instance.resetForTest();
    requests = [];
    mode = 'mock';
    submissions = [];
    userPoints = 3;
    failNext = false;
    SyncService.instance.apiKeyOverride = 'test-key';
    SyncService.instance.client = MockClient((req) async {
      final b = (jsonDecode(req.body) as Map).cast<String, dynamic>();
      requests.add(b);
      if (failNext) {
        failNext = false;
        throw http.ClientException('offline');
      }
      Map<String, Object?> user() => {'id': 2, 'display_name': 'Plain', 'points': userPoints};
      switch (b['op']) {
        case 'authGoogle':
          return ok({'token': 'e' * 64, 'user': user()});
        case 'me':
          return ok({'user': user()});
        case 'supportInfo':
          return ok({
            'mode': mode,
            'tiers': [
              {'id': 'support_1', 'label': 'Ink', 'cents': 100, 'currency': 'USD', 'points': 100},
              {'id': 'support_5', 'label': 'Quill', 'cents': 500, 'currency': 'USD', 'points': 600},
            ],
            'mine': {'count': userPoints > 3 ? 1 : 0, 'points': userPoints - 3},
          });
        case 'supportPurchase':
          userPoints += 600;
          return ok({'points': 600, 'already': false, 'tier': b['tier'], 'user': user()});
        case 'submitEvent':
          userPoints += 10;
          submissions.insert(0, {'id': submissions.length + 1, 'title': b['title'], 'state': 'waiting',
                                 'year': 1814, 'month': 3, 'day': 2, 'place': 'Surat'});
          return ok({'submission_id': submissions.length, 'points': 10, 'already': false, 'user': user()});
        case 'mySubmissions':
          return ok({'items': submissions});
      }
      return http.Response(jsonEncode({'ok': false, 'error': 'op'}), 400);
    });
    AuthService.instance.googleIdTokenOverride = () async => 'g';
    await AuthService.instance.signInWithGoogle();
    await EngagementService.instance.drain();
  });

  tearDown(() {
    SyncService.instance.apiKeyOverride = null;
    AuthService.instance.resetForTest();
  });

  Future<void> pumpPage(WidgetTester tester, Widget page) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: buildAppTheme(), home: page));
    await tester.pumpAndSettle();
  }

  testWidgets('support: mock purchase earns points; one order id per purchase', (tester) async {
    await pumpPage(tester, const SupportPage());
    expect(find.text('Test mode: purchases are simulated and no money is charged.'), findsOneWidget);
    expect(find.text('Quill · \$5'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('buy_support_5')));
    await tester.pumpAndSettle();
    expect(find.textContaining('no money is charged. You get 600 points.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('support_confirm')));
    await tester.pumpAndSettle();
    final buy = requests.singleWhere((r) => r['op'] == 'supportPurchase');
    expect(buy['tier'], 'support_5');
    expect(buy['provider'], 'mock');
    expect(buy['order_id'] as String, startsWith('mock-'));
    expect(find.text('Thank you! +600 points'), findsOneWidget);
    expect(AuthService.instance.user!.points, 603);
    expect(find.byKey(const ValueKey('support_mine')), findsOneWidget);
  });

  testWidgets('support: a dropped confirmation retries the same order', (tester) async {
    await pumpPage(tester, const SupportPage());
    failNext = true;
    await tester.tap(find.byKey(const ValueKey('buy_support_1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('support_confirm')));
    await tester.pumpAndSettle();
    expect(find.textContaining('will be retried'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('buy_support_1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('support_confirm')));
    await tester.pumpAndSettle();
    final orders = requests.where((r) => r['op'] == 'supportPurchase').map((r) => r['order_id']).toList();
    expect(orders.length, 2);
    expect(orders[0], orders[1], reason: 'same order, so the server pays once');
  });

  testWidgets('support: off, or cancelled', (tester) async {
    mode = 'off';
    await pumpPage(tester, const SupportPage());
    expect(find.text('Support opens soon'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('buy_support_1'))).onPressed, isNull);

    mode = 'mock';
    SupportService.instance.provider = _CancelProvider();
    await pumpPage(tester, const SupportPage());
    await tester.pumpWidget(Container());
    await pumpPage(tester, const SupportPage());
    await tester.tap(find.byKey(const ValueKey('buy_support_1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('support_confirm')));
    await tester.pumpAndSettle();
    expect(requests.where((r) => r['op'] == 'supportPurchase'), isEmpty);
  });

  testWidgets('submit an event (Hijri date) and see it waiting', (tester) async {
    await pumpPage(tester, const SubmitEventPage());
    await tester.tap(find.byKey(const ValueKey('sub_send')));
    await tester.pumpAndSettle();
    expect(find.text('Required'), findsWidgets, reason: 'nothing sent before the form is valid');
    expect(requests.where((r) => r['op'] == 'submitEvent'), isEmpty);

    await tester.enterText(find.byKey(const ValueKey('sub_title')), 'Founding of the Jamea');
    await tester.enterText(find.byKey(const ValueKey('sub_summary')), 'A seminary is founded in Surat.');
    await tester.tap(find.byKey(const ValueKey('sub_hijri')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('sub_day')), '10');
    await tester.enterText(find.byKey(const ValueKey('sub_year')), '1229');
    await tester.tap(find.byKey(const ValueKey('sub_month_true')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Jumada al-Ula').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('sub_place')), 'Surat');
    await tester.enterText(find.byKey(const ValueKey('sub_country')), 'India');
    await tester.enterText(find.byKey(const ValueKey('sub_people')), 'Syedna Abdeali Saifuddin, ');
    await tester.enterText(find.byKey(const ValueKey('sub_source')), 'A family chronicle');
    await tester.tap(find.byKey(const ValueKey('sub_send')));
    await tester.pumpAndSettle();

    final sent = requests.singleWhere((r) => r['op'] == 'submitEvent');
    expect(sent['date'], {'calendar': 'hijri', 'year': 1229, 'month': 5, 'day': 10, 'precision': 'day'});
    expect(sent['place'], {'name': 'Surat', 'country': 'India'});
    expect(sent['people'], ['Syedna Abdeali Saifuddin']);
    expect(sent['sources'], [{'title': 'A family chronicle'}]);
    expect((sent['client_id'] as String).length, greaterThanOrEqualTo(8));
    expect(find.textContaining('+10 points'), findsWidgets);
    expect(find.text('YOUR SUBMISSIONS'), findsOneWidget);
    expect(find.text('Waiting for review'), findsOneWidget);
    expect(AuthService.instance.user!.points, 13);
  });
}
