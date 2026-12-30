import 'package:jadavil/services/sync_service.dart';

/// A person in Jadavil, as the `people` op finds them.
class PersonHit {
  const PersonHit({required this.id, required this.name, this.description, this.events = 0});
  final int id;
  final String name;
  final String? description;

  /// How many events they are on.
  final int events;

  factory PersonHit.fromJson(Map<String, dynamic> j) => PersonHit(
        id: (j['id'] as num).toInt(),
        name: j['name'] as String? ?? '',
        description: j['description'] as String?,
        events: (j['events'] as num?)?.toInt() ?? 0,
      );
}

/// A place in Jadavil, as the `places` op finds it.
class PlaceHit {
  const PlaceHit({required this.id, required this.name, this.area, this.country, this.events = 0});
  final int id;
  final String name;
  final String? area;
  final String? country;
  final int events;

  /// "Fustat · Cairo · Egypt".
  String get label => [name, area, country].whereType<String>().where((s) => s.isNotEmpty).join(' · ');

  factory PlaceHit.fromJson(Map<String, dynamic> j) => PlaceHit(
        id: (j['id'] as num).toInt(),
        name: j['name'] as String? ?? '',
        area: j['area'] as String?,
        country: j['country'] as String?,
        events: (j['events'] as num?)?.toInt() ?? 0,
      );
}

/// Find the people and places already in Jadavil, so a reader adding one
/// to an event picks it rather than typing a second copy. Online; only
/// people and places on events the reader can see come back.
class LookupService {
  LookupService._();
  static final LookupService instance = LookupService._();

  Future<List<PersonHit>> people(String q, {int limit = 10}) async {
    final body = await SyncService.instance.call({'op': 'people', 'q': q, 'limit': limit});
    return [for (final p in (body['people'] as List? ?? const [])) PersonHit.fromJson((p as Map).cast<String, dynamic>())];
  }

  Future<List<PlaceHit>> places(String q, {int limit = 10}) async {
    final body = await SyncService.instance.call({'op': 'places', 'q': q, 'limit': limit});
    return [for (final p in (body['places'] as List? ?? const [])) PlaceHit.fromJson((p as Map).cast<String, dynamic>())];
  }
}
