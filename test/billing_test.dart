import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/pages/support.dart';
import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/calendar_service.dart';
import 'package:jadavil/services/dbhelper.dart';
import 'package:jadavil/services/engagement_service.dart';
import 'package:jadavil/services/play_purchase_provider.dart';
import 'package:jadavil/services/support_service.dart';
import 'package:jadavil/services/sync_service.dart';
import 'package:jadavil/theme.dart';

/// A store that hands out Play-shaped receipts without the plugin.
class _FakeStore implements PurchaseProvider {
  int bought = 0;
  final finished = <String>[];
  bool ready = true;
  void Function(Receipt r)? lateCb;

  @override
  String get id => 'play';
  @override
  Future<bool> available() async => ready;
  @override
  Future<Map<String, String>> prices(Iterable<String> tiers) async => {for (final t in tiers) t: '₹${tiers.toList().indexOf(t) + 1}00'};
  @override
  Future<Receipt?> buy(String tier, {String? accountTag}) async {
    expect(accountTag, 'tag-2', reason: 'the purchase is bound to the reader');
    bought++;
    return Receipt(tier: tier, provider: 'play', token: 'tok-$tier-$bought', orderId: 'GPA.$bought');
  }

  @override
  Future<void> finish(Receipt r) async => finished.add(r.token!);
  @override
  set onLateReceipt(void Function(Receipt r)? cb) => lateCb = cb;
}

/// Enough of InAppPurchase for PlayPurchaseProvider.
class _FakeIap implements InAppPurchase {
  final updates = StreamController<List<PurchaseDetails>>.broadcast();
  final completed = <String>[];
  PurchaseParam? lastParam;
  bool? lastAutoConsume;

  @override
  Stream<List<PurchaseDetails>> get purchaseStream => updates.stream;
  @override
  Future<bool> isAvailable() async => true;
  @override
  Future<ProductDetailsResponse> queryProductDetails(Set<String> identifiers) async => ProductDetailsResponse(
        productDetails: [
          for (final id in identifiers)
            ProductDetails(id: id, title: id, description: '', price: '€4.99', rawPrice: 4.99, currencyCode: 'EUR'),
        ],
        notFoundIDs: const [],
      );
  @override
  Future<bool> buyConsumable({required PurchaseParam purchaseParam, bool autoConsume = true}) async {
    lastParam = purchaseParam;
    lastAutoConsume = autoConsume;
    return true;
  }

  @override
  Future<void> completePurchase(PurchaseDetails purchase) async => completed.add(purchase.productID);
  @override
  Future<void> restorePurchases({String? applicationUserName}) async {}
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

PurchaseDetails _purchase(String product, PurchaseStatus status, {String token = 'tok-1'}) => PurchaseDetails(
      purchaseID: 'GPA.1',
      productID: product,
      verificationData: PurchaseVerificationData(localVerificationData: '{}', serverVerificationData: token, source: 'google_play'),
      transactionDate: '0',
      status: status,
    )..pendingCompletePurchase = true;

void main() {
  late List<Map<String, dynamic>> requests;
  late _FakeStore store;
  late List<String> answers; // what supportPurchase answers next: 'ok', an error code, or 'offline'

  http.Response ok(Map<String, Object?> b) => http.Response(jsonEncode({'ok': true, ...b}), 200,
      headers: {'content-type': 'application/json; charset=utf-8'});

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await CalendarService.instance.load();
    DBHelper.instance.useMemoryForTest();
    AuthService.instance.resetForTest();
    SupportService.instance.resetForTest();
    store = _FakeStore();
    SupportService.instance.providers['play'] = store;
    requests = [];
    answers = [];
    var points = 0;
    SyncService.instance.apiKeyOverride = 'test-key';
    SyncService.instance.client = MockClient((req) async {
      final b = (jsonDecode(req.body) as Map).cast<String, dynamic>();
      requests.add(b);
      Map<String, Object?> user() => {'id': 2, 'display_name': 'Plain', 'points': points};
      switch (b['op']) {
        case 'authGoogle':
          return ok({'token': 'e' * 64, 'user': user()});
        case 'me':
          return ok({'user': user()});
        case 'supportInfo':
          return ok({
            'mode': 'play',
            'account_tag': 'tag-2',
            'tiers': [
              {'id': 'support_1', 'label': 'Ink', 'cents': 100, 'currency': 'USD', 'points': 100},
              {'id': 'support_5', 'label': 'Quill', 'cents': 500, 'currency': 'USD', 'points': 600},
            ],
            'mine': {'count': 0, 'points': 0},
          });
        case 'supportPurchase':
          final a = answers.isEmpty ? 'ok' : answers.removeAt(0);
          if (a == 'offline') throw http.ClientException('offline');
          if (a != 'ok') {
            return http.Response(jsonEncode({'ok': false, 'error': a, 'final': SupportService.finalErrors.contains(a)}), 400);
          }
          points += 600;
          return ok({'points': 600, 'already': false, 'tier': b['tier'], 'user': user()});
      }
      return http.Response(jsonEncode({'ok': false, 'error': 'op'}), 400);
    });
    AuthService.instance.googleIdTokenOverride = () async => 'g';
    await AuthService.instance.signInWithGoogle();
    await EngagementService.instance.drain();
    await SupportService.instance.info();
  });

  tearDown(() {
    SyncService.instance.apiKeyOverride = null;
    AuthService.instance.resetForTest();
  });

  List<Map<String, dynamic>> sent() => requests.where((r) => r['op'] == 'supportPurchase').toList();

  test('play: the token goes to the server, then the store closes the purchase', () async {
    final r = await SupportService.instance.purchase('support_5');
    expect(r!.points, 600);
    expect(sent().single, {'op': 'supportPurchase', 'tier': 'support_5', 'provider': 'play', 'purchase_token': 'tok-support_5-1'});
    expect(store.finished, ['tok-support_5-1']);
    expect(await SupportService.instance.pending(), isEmpty);
    expect(AuthService.instance.user!.points, 600);
  });

  test('a lost answer keeps the receipt, survives a restart, and is sent again (not bought again)', () async {
    answers = ['offline'];
    await expectLater(SupportService.instance.purchase('support_5'), throwsA(isA<http.ClientException>()));
    expect((await SupportService.instance.pending()).single.token, 'tok-support_5-1');
    expect(store.finished, isEmpty, reason: 'not closed until the server answers');
    // The app restarts: the queue comes back from the device.
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString('support_pending_v1');
    SupportService.instance.resetForTest();
    SupportService.instance.providers['play'] = store;
    await prefs.setString('support_pending_v1', saved!);
    await SupportService.instance.start();
    expect(sent().map((r) => r['purchase_token']), ['tok-support_5-1', 'tok-support_5-1']);
    expect(store.bought, 1);
    expect(store.finished, ['tok-support_5-1']);
    expect(await SupportService.instance.pending(), isEmpty);
  });

  test('final refusals close the purchase; retryable ones keep it', () async {
    answers = ['play_pending'];
    await expectLater(SupportService.instance.purchase('support_1'), throwsA(isA<ApiException>()));
    expect((await SupportService.instance.pending()).length, 1);
    expect(store.finished, isEmpty);
    answers = ['play_invalid'];
    await expectLater(SupportService.instance.purchase('support_1'), throwsA(isA<ApiException>()));
    expect(store.bought, 1, reason: 'the waiting receipt was retried, not a new payment');
    expect(await SupportService.instance.pending(), isEmpty);
    expect(store.finished, ['tok-support_1-1']);
  });

  test('a late payment (pending that completed) is queued and sent', () async {
    await SupportService.instance.start();
    store.lateCb!(const Receipt(tier: 'support_5', provider: 'play', token: 'tok-late-1'));
    await pumpEventQueue();
    await SupportService.instance.deliverPending();
    expect(sent().single['purchase_token'], 'tok-late-1');
    expect(store.finished, ['tok-late-1']);
  });

  test("another reader's receipt is not sent from this account", () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('support_pending_v1', jsonEncode([
      const Receipt(tier: 'support_1', provider: 'play', token: 'tok-other', userId: 99).toJson(),
    ]));
    SupportService.instance.resetForTest();
    SupportService.instance.providers['play'] = store;
    await SupportService.instance.info();
    await SupportService.instance.deliverPending();
    expect(sent(), isEmpty);
    expect((await SupportService.instance.pending()).length, 1);
  });

  testWidgets('page: store prices, Play wording, and no store on this device', (tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: buildAppTheme(), home: const SupportPage()));
    await tester.pumpAndSettle();
    expect(find.text('Quill · ₹200'), findsOneWidget, reason: "the store's price, in the reader's currency");
    await tester.tap(find.byKey(const ValueKey('buy_support_5')));
    await tester.pumpAndSettle();
    expect(find.textContaining('through Google Play'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('support_confirm')));
    await tester.pumpAndSettle();
    expect(find.text('Thank you! +600 points'), findsOneWidget);

    store.ready = false;
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(MaterialApp(theme: buildAppTheme(), home: const SupportPage()));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('support_no_store')), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('buy_support_1'))).onPressed, isNull);
  });

  group('PlayPurchaseProvider', () {
    late _FakeIap iap;
    late PlayPurchaseProvider play;
    final lateOnes = <Receipt>[];

    setUp(() {
      iap = _FakeIap();
      play = PlayPurchaseProvider(iap)..onLateReceipt = lateOnes.add;
      lateOnes.clear();
    });

    test('buys a consumable bound to the reader; the stream gives the token', () async {
      expect(await play.prices(['support_5']), {'support_5': '€4.99'});
      final f = play.buy('support_5', accountTag: 'tag-2');
      await pumpEventQueue();
      expect(iap.lastParam!.applicationUserName, 'tag-2');
      expect(iap.lastAutoConsume, isTrue);
      iap.updates.add([_purchase('support_5', PurchaseStatus.purchased, token: 'tok-9')]);
      final r = await f;
      expect((r!.provider, r.tier, r.token, r.orderId), ('play', 'support_5', 'tok-9', 'GPA.1'));
      expect(iap.completed, isEmpty, reason: 'closed only after the server answered');
      await play.finish(r);
      expect(iap.completed, ['support_5']);
    });

    test('cancelled gives null; pending throws, then arrives late', () async {
      var f = play.buy('support_1');
      await pumpEventQueue();
      iap.updates.add([_purchase('support_1', PurchaseStatus.canceled)]);
      expect(await f, isNull);
      f = play.buy('support_1');
      await pumpEventQueue();
      iap.updates.add([_purchase('support_1', PurchaseStatus.pending)]);
      await expectLater(f, throwsA(isA<PurchasePending>()));
      iap.updates.add([_purchase('support_1', PurchaseStatus.purchased, token: 'tok-cash')]);
      await pumpEventQueue();
      expect(lateOnes.single.token, 'tok-cash');
    });
  });
}
