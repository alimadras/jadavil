import 'package:flutter/foundation.dart';

import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/ids.dart';
import 'package:jadavil/services/sync_service.dart';

/// A way to take payment. The store returns an order id the server can
/// check; [MockPurchaseProvider] stands in until Play Billing (Phase 9).
abstract class PurchaseProvider {
  /// Server name: `mock`, later `play` / `apple`.
  String get id;

  /// Take payment for [tier]. Returns the order id, or null if cancelled.
  Future<String?> buy(String tier);
}

/// Test purchases: no money moves. The server only accepts them when
/// `$JADAVIL_SUPPORT_MODE = 'mock'`.
class MockPurchaseProvider implements PurchaseProvider {
  @override
  String get id => 'mock';

  @override
  Future<String?> buy(String tier) async => 'mock-${newClientId()}';
}

class SupportTier {
  const SupportTier({required this.id, required this.label, required this.cents, required this.currency, required this.points});
  final String id;
  final String label;
  final int cents;
  final String currency;
  final int points;

  String get price => currency == 'USD' ? '\$${(cents / 100).toStringAsFixed(cents % 100 == 0 ? 0 : 2)}' : '$cents $currency';

  factory SupportTier.fromJson(Map<String, dynamic> j) => SupportTier(
        id: j['id'] as String,
        label: j['label'] as String? ?? j['id'] as String,
        cents: (j['cents'] as num).toInt(),
        currency: j['currency'] as String? ?? 'USD',
        points: (j['points'] as num).toInt(),
      );
}

class SupportInfo {
  const SupportInfo({required this.mode, required this.tiers, this.myCount, this.myPoints});
  final String mode; // off | mock | play
  final List<SupportTier> tiers;
  final int? myCount, myPoints;
  bool get open => mode != 'off';
}

class SupportResult {
  const SupportResult(this.points, {this.already = false});
  final int points;
  final bool already;
}

class SupportService {
  SupportService._();
  static final SupportService instance = SupportService._();

  PurchaseProvider provider = MockPurchaseProvider();

  /// An order paid for but not yet confirmed by the server (network drop):
  /// retried with the same order id, so it is never paid twice nor lost.
  ({String tier, String order})? _unconfirmed;

  @visibleForTesting
  void resetForTest() {
    provider = MockPurchaseProvider();
    _unconfirmed = null;
  }

  Future<SupportInfo> info() async {
    final b = await SyncService.instance.call({'op': 'supportInfo'});
    final mine = b['mine'] as Map?;
    return SupportInfo(
      mode: b['mode'] as String? ?? 'off',
      tiers: [for (final t in (b['tiers'] as List? ?? const [])) SupportTier.fromJson((t as Map).cast())],
      myCount: (mine?['count'] as num?)?.toInt(),
      myPoints: (mine?['points'] as num?)?.toInt(),
    );
  }

  /// Buy [tier]. Null when the reader cancelled the payment.
  Future<SupportResult?> purchase(String tier) async {
    final pending = _unconfirmed;
    final order = pending != null && pending.tier == tier ? pending.order : await provider.buy(tier);
    if (order == null) return null;
    _unconfirmed = (tier: tier, order: order);
    final b = await SyncService.instance.call({
      'op': 'supportPurchase',
      'tier': tier,
      'provider': provider.id,
      'order_id': order,
    });
    _unconfirmed = null;
    if (b['user'] is Map) await AuthService.instance.applyServerUser(b['user']);
    return SupportResult((b['points'] as num?)?.toInt() ?? 0, already: b['already'] == true);
  }
}
