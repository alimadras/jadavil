import 'dart:math';

final _rand = Random.secure();

/// A client-made id (time + 96 random bits) for idempotent requests:
/// a retried submit or purchase carries the same id.
String newClientId() {
  final b = List<int>.generate(12, (_) => _rand.nextInt(256));
  final hex = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}-$hex';
}
