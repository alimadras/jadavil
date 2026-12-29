import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/ids.dart';
import 'package:jadavil/services/play_purchase_provider.dart';
import 'package:jadavil/services/sync_service.dart';

/// Proof of one payment, sent to the server (`supportPurchase`), which
/// checks it and awards the points. Kept on the device until the server has
/// answered for it, so a payment is never lost to a closed app or a dropped
/// connection, and never paid twice (the server is idempotent on it).
class Receipt {
  const Receipt({required this.tier, required this.provider, this.orderId, this.token, this.userId});

  final String tier;

  /// `mock` | `play`
  final String provider;
  final String? orderId;

  /// Play's purchase token: what the server verifies with Google.
  final String? token;

  /// The reader who paid; only they can deliver it.
  final int? userId;

  String get key => token ?? orderId ?? tier;

  Receipt forUser(int? id) => Receipt(tier: tier, provider: provider, orderId: orderId, token: token, userId: id);

  Map<String, Object?> toJson() =>
      {'tier': tier, 'provider': provider, 'order_id': orderId, 'token': token, 'user_id': userId};

  factory Receipt.fromJson(Map<String, dynamic> j) => Receipt(
        tier: j['tier'] as String,
        provider: j['provider'] as String,
        orderId: j['order_id'] as String?,
        token: j['token'] as String?,
        userId: (j['user_id'] as num?)?.toInt(),
      );

  Map<String, Object?> request() => {
        'op': 'supportPurchase',
        'tier': tier,
        'provider': provider,
        if (token != null) 'purchase_token': token else 'order_id': orderId,
      };
}

/// The payment was started but the store is still waiting for the money
/// (e.g. cash at a shop). The points arrive once it completes.
class PurchasePending implements Exception {
  const PurchasePending();
}

/// A way to take payment.
abstract class PurchaseProvider {
  /// Server name: `mock` or `play`.
  String get id;

  /// Whether payments can be taken on this device now.
  Future<bool> available();

  /// Store prices by tier id, in the reader's currency (empty: use the list price).
  Future<Map<String, String>> prices(Iterable<String> tiers);

  /// Take payment for [tier]. Null if the reader cancelled; throws
  /// [PurchasePending] when the store is still waiting for the money.
  /// [accountTag] binds the purchase to this reader (server `account_tag`).
  Future<Receipt?> buy(String tier, {String? accountTag});

  /// The server has answered for [r]: let the store close the purchase.
  Future<void> finish(Receipt r);

  /// Payments that arrive outside [buy]: a pending one that completed, or
  /// one the app closed on before seeing. The service queues and sends them.
  set onLateReceipt(void Function(Receipt r)? cb);
}

/// Test purchases: no money moves. The server only accepts them when
/// `$JADAVIL_SUPPORT_MODE = 'mock'`.
class MockPurchaseProvider implements PurchaseProvider {
  @override
  String get id => 'mock';

  @override
  Future<bool> available() async => true;

  @override
  Future<Map<String, String>> prices(Iterable<String> tiers) async => const {};

  @override
  Future<Receipt?> buy(String tier, {String? accountTag}) async =>
      Receipt(tier: tier, provider: id, orderId: 'mock-${newClientId()}');

  @override
  Future<void> finish(Receipt r) async {}

  @override
  set onLateReceipt(void Function(Receipt r)? cb) {}
}

class SupportTier {
  const SupportTier({required this.id, required this.label, required this.cents, required this.currency, required this.points, this.storePrice});
  final String id;
  final String label;
  final int cents;
  final String currency;
  final int points;

  /// The store's price in the reader's currency, when the store gave one.
  final String? storePrice;

  String get listPrice => currency == 'USD' ? '\$${(cents / 100).toStringAsFixed(cents % 100 == 0 ? 0 : 2)}' : '$cents $currency';
  String get price => storePrice ?? listPrice;

  SupportTier withStorePrice(String? p) =>
      SupportTier(id: id, label: label, cents: cents, currency: currency, points: points, storePrice: p);

  factory SupportTier.fromJson(Map<String, dynamic> j) => SupportTier(
        id: j['id'] as String,
        label: j['label'] as String? ?? j['id'] as String,
        cents: (j['cents'] as num).toInt(),
        currency: j['currency'] as String? ?? 'USD',
        points: (j['points'] as num).toInt(),
      );
}

class SupportInfo {
  const SupportInfo({required this.mode, required this.tiers, this.myCount, this.myPoints, this.storeReady = true});
  final String mode; // off | mock | play
  final List<SupportTier> tiers;
  final int? myCount, myPoints;

  /// False when the server takes Play payments but this device can't
  /// (no Play Store, not Android).
  final bool storeReady;
  bool get open => mode != 'off' && storeReady;
}

class SupportResult {
  const SupportResult(this.points, {this.already = false});
  final int points;
  final bool already;
}

class SupportService {
  SupportService._();
  static final SupportService instance = SupportService._();

  static const _kQueue = 'support_pending_v1';

  /// Server errors after which a receipt is finished and dropped: retrying
  /// can never succeed. Anything else (network, play_pending,
  /// play_unreachable, support_off, ...) keeps it queued.
  static const finalErrors = {
    'play_invalid', 'play_canceled', 'play_test', 'play_other_account', 'order_used',
    'field:purchase_token', 'field:order_id', 'field:tier', 'field:provider',
  };

  /// Providers by server mode. Play exists only on Android.
  final Map<String, PurchaseProvider> providers = {
    'mock': MockPurchaseProvider(),
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) 'play': PlayPurchaseProvider(),
  };

  String _mode = 'off';
  String? _accountTag;
  List<Receipt>? _queue;
  Future<void>? _delivering;

  /// The provider for the server's current mode (null: none on this device).
  PurchaseProvider? get provider => providers[_mode];

  /// Boot: listen for late payments and send any receipt still waiting.
  Future<void> start() async {
    for (final p in providers.values) {
      p.onLateReceipt = (r) => unawaited(_late(r));
    }
    final play = providers['play'];
    if (play is PlayPurchaseProvider) unawaited(play.restore());
    await deliverPending();
  }

  Future<void> _late(Receipt r) async {
    await _enqueue(r.forUser(r.userId ?? AuthService.instance.user?.id));
    // A run already going may have passed this receipt: run again after it.
    await _delivering;
    await deliverPending();
    lateDelivered.value++;
  }

  /// Bumped after a late payment was sent (the Support page reloads).
  final ValueNotifier<int> lateDelivered = ValueNotifier(0);

  Future<List<Receipt>> _load() async {
    if (_queue != null) return _queue!;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kQueue);
    var q = <Receipt>[];
    if (raw != null) {
      try {
        q = [for (final j in jsonDecode(raw) as List) Receipt.fromJson((j as Map).cast())];
      } catch (_) {}
    }
    return _queue = q;
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kQueue, jsonEncode([for (final r in _queue!) r.toJson()]));
  }

  Future<void> _enqueue(Receipt r) async {
    final q = await _load();
    if (q.any((x) => x.key == r.key)) return;
    q.add(r);
    await _save();
  }

  Future<void> _drop(Receipt r) async {
    final q = await _load();
    q.removeWhere((x) => x.key == r.key);
    await _save();
  }

  /// Receipts paid for but not yet confirmed by the server.
  Future<List<Receipt>> pending() async => List.unmodifiable(await _load());

  @visibleForTesting
  void resetForTest() {
    providers
      ..clear()
      ..['mock'] = MockPurchaseProvider();
    _mode = 'off';
    _accountTag = null;
    _queue = null;
    _delivering = null;
  }

  Future<SupportInfo> info() async {
    final b = await SyncService.instance.call({'op': 'supportInfo'});
    final mine = b['mine'] as Map?;
    _mode = b['mode'] as String? ?? 'off';
    _accountTag = b['account_tag'] as String?;
    var tiers = [for (final t in (b['tiers'] as List? ?? const [])) SupportTier.fromJson((t as Map).cast())];
    var ready = true;
    final p = provider;
    if (_mode != 'off') {
      ready = p != null && await p.available();
      if (ready) {
        try {
          final prices = await p.prices(tiers.map((t) => t.id));
          tiers = [for (final t in tiers) t.withStorePrice(prices[t.id])];
        } catch (_) {}
      }
    }
    unawaited(deliverPending());
    return SupportInfo(
      mode: _mode,
      tiers: tiers,
      myCount: (mine?['count'] as num?)?.toInt(),
      myPoints: (mine?['points'] as num?)?.toInt(),
      storeReady: ready,
    );
  }

  /// Buy [tier]. Null when the reader cancelled. A receipt of the same tier
  /// still waiting for the server is sent again instead of paying twice.
  Future<SupportResult?> purchase(String tier) async {
    final p = provider;
    if (p == null) throw StateError('no_store');
    final me = AuthService.instance.user?.id;
    final waiting = (await _load()).where((r) => r.tier == tier && r.provider == p.id && r.userId == me);
    var r = waiting.isEmpty ? null : waiting.first;
    if (r == null) {
      final bought = await p.buy(tier, accountTag: _accountTag);
      if (bought == null) return null;
      r = bought.forUser(me);
      await _enqueue(r);
    }
    return _deliver(r);
  }

  /// Send the receipt. Confirmed or refused for good: the store closes it
  /// and it leaves the queue. Otherwise it stays queued and this throws.
  Future<SupportResult> _deliver(Receipt r) async {
    try {
      final b = await SyncService.instance.call(r.request());
      await _drop(r);
      await providers[r.provider]?.finish(r);
      if (b['user'] is Map) await AuthService.instance.applyServerUser(b['user']);
      return SupportResult((b['points'] as num?)?.toInt() ?? 0, already: b['already'] == true);
    } on ApiException catch (e) {
      if (finalErrors.contains(e.error)) {
        await _drop(r);
        await providers[r.provider]?.finish(r);
      }
      rethrow;
    }
  }

  /// Send every queued receipt of the signed-in reader (boot, Support page,
  /// a late payment). Failures stay queued for next time.
  Future<void> deliverPending() => _delivering ??= _deliverAll().whenComplete(() => _delivering = null);

  Future<void> _deliverAll() async {
    if (!AuthService.instance.signedIn || !SyncService.instance.isConfigured) return;
    final me = AuthService.instance.user?.id;
    for (final r in List.of(await _load())) {
      if (r.userId != null && r.userId != me) continue;
      try {
        await _deliver(r);
      } catch (_) {}
    }
  }
}
