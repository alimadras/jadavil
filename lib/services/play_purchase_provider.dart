import 'dart:async';

import 'package:in_app_purchase/in_app_purchase.dart';

import 'package:jadavil/services/support_service.dart';

/// Google Play Billing through the `in_app_purchase` plugin. The tiers are
/// consumable in-app products whose ids are the tier ids (support_1, ...).
///
/// The app never decides that a payment is good: it hands the purchase
/// token to the server, which checks it with Google before any points.
/// Purchases are bought with `autoConsume`, so a tier can be bought again;
/// the token stays verifiable after consumption, and [SupportService] keeps
/// it until the server has answered.
class PlayPurchaseProvider implements PurchaseProvider {
  PlayPurchaseProvider([InAppPurchase? iap]) : _iapOverride = iap;

  final InAppPurchase? _iapOverride;
  InAppPurchase get _iap => _iapOverride ?? InAppPurchase.instance;

  StreamSubscription<List<PurchaseDetails>>? _sub;
  final Map<String, ProductDetails> _products = {};
  final Map<String, Completer<Receipt?>> _waiting = {};
  final Map<String, PurchaseDetails> _open = {};
  void Function(Receipt r)? _late;

  @override
  String get id => 'play';

  @override
  set onLateReceipt(void Function(Receipt r)? cb) => _late = cb;

  void _listen() {
    _sub ??= _iap.purchaseStream.listen(_onUpdates, onError: (Object _) {});
  }

  @override
  Future<bool> available() async {
    _listen();
    try {
      return await _iap.isAvailable();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<Map<String, String>> prices(Iterable<String> tiers) async {
    if (!await available()) return const {};
    final r = await _iap.queryProductDetails(tiers.toSet());
    for (final p in r.productDetails) {
      _products[p.id] = p;
    }
    return {for (final p in r.productDetails) p.id: p.price};
  }

  /// Ask the store for purchases the app has not finished (it closed
  /// before seeing them). They arrive through the stream as late receipts.
  Future<void> restore() async {
    if (!await available()) return;
    try {
      await _iap.restorePurchases();
    } catch (_) {}
  }

  @override
  Future<Receipt?> buy(String tier, {String? accountTag}) async {
    _listen();
    if (!_products.containsKey(tier)) await prices([tier]);
    final product = _products[tier];
    if (product == null) throw StateError('store_product_missing:$tier');
    final done = Completer<Receipt?>();
    _waiting[tier] = done;
    final started = await _iap.buyConsumable(
      purchaseParam: PurchaseParam(productDetails: product, applicationUserName: accountTag),
    );
    if (!started) {
      _waiting.remove(tier);
      return null;
    }
    return done.future;
  }

  void _onUpdates(List<PurchaseDetails> updates) {
    for (final p in updates) {
      final waiting = _waiting.remove(p.productID);
      final status = p.status;
      if (status == PurchaseStatus.purchased || status == PurchaseStatus.restored) {
        final token = p.verificationData.serverVerificationData;
        final r = Receipt(tier: p.productID, provider: id, token: token, orderId: p.purchaseID);
        _open[token] = p;
        if (waiting != null) {
          waiting.complete(r);
        } else {
          _late?.call(r);
        }
      } else if (status == PurchaseStatus.pending) {
        // Arrives again as purchased once the money is in: a late receipt.
        waiting?.completeError(const PurchasePending());
      } else {
        if (p.pendingCompletePurchase) unawaited(_iap.completePurchase(p));
        if (status == PurchaseStatus.canceled) {
          waiting?.complete(null);
        } else {
          waiting?.completeError(StateError(p.error?.message ?? 'store_error'));
        }
      }
    }
  }

  @override
  Future<void> finish(Receipt r) async {
    final p = r.token == null ? null : _open.remove(r.token);
    if (p != null && p.pendingCompletePurchase) await _iap.completePurchase(p);
  }
}
