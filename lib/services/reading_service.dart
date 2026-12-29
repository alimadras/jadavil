import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The language the reader wants events in. When readers have promoted a
/// translation into it, cards and the event page show that; otherwise the
/// original. Null = always the original.
class ReadingService {
  ReadingService._();
  static final ReadingService instance = ReadingService._();

  static const _kKey = 'reading_lang_v1';

  final ValueNotifier<String?> lang = ValueNotifier<String?>(null);

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    lang.value = prefs.getString(_kKey);
  }

  Future<void> setLang(String? code) async {
    lang.value = code;
    final prefs = await SharedPreferences.getInstance();
    if (code == null) {
      await prefs.remove(_kKey);
    } else {
      await prefs.setString(_kKey, code);
    }
  }
}
