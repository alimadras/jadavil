import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show WidgetsBinding;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:jadavil/data/countries.dart';

/// Where the reader is, for the personal "Most relevant" ranking: an ISO
/// country code. By default the phone's region (its locale, e.g. en_IN ->
/// India); the *Calendar & language* page can set another or none. Stays on
/// the phone.
class HomePlaceService {
  HomePlaceService._();
  static final HomePlaceService instance = HomePlaceService._();

  /// 'auto' (the phone's region), 'none', or an ISO code.
  static const _kKey = 'home_country_v1';

  /// The chosen setting: null = automatic.
  final ValueNotifier<String?> choice = ValueNotifier<String?>(null);

  /// The region code the phone reports (test hook).
  @visibleForTesting
  String? deviceIsoOverride;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final v = prefs.getString(_kKey);
    choice.value = v == null || v == 'auto' ? null : v;
  }

  Future<void> set(String? iso) async {
    choice.value = iso;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kKey, iso ?? 'auto');
  }

  String? get deviceIso {
    if (deviceIsoOverride != null) return deviceIsoOverride;
    try {
      return WidgetsBinding.instance.platformDispatcher.locale.countryCode?.toUpperCase();
    } catch (_) {
      return null;
    }
  }

  /// The ISO code in effect: the choice, else the phone's region; null for none.
  String? get iso {
    final c = choice.value;
    if (c == 'none') return null;
    return c ?? deviceIso;
  }

  /// (country, region) as event places store them, or null.
  (String, String?)? get place => iso == null ? null : kCountriesByIso[iso];

  @visibleForTesting
  void resetForTest() {
    choice.value = null;
    deviceIsoOverride = null;
  }
}
