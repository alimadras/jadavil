import 'package:flutter/foundation.dart';

import 'package:jadavil/models/event.dart';
import 'package:jadavil/services/sync_service.dart';

/// What the reader searches for. Every field given must match (the server
/// ANDs them); [year] is written as people write it: negative = BCE / BH.
@immutable
class SearchQuery {
  const SearchQuery({
    this.text,
    this.person,
    this.place,
    this.source,
    this.hijri = false,
    this.year,
    this.month,
    this.day,
    this.fatimidOnly = false,
  });

  final String? text, person, place, source;
  final bool hijri;
  final int? year, month, day;
  final bool fatimidOnly;

  static String? _clean(String? s) {
    final t = s?.trim();
    return t == null || t.isEmpty ? null : t;
  }

  bool get isEmpty =>
      _clean(text) == null &&
      _clean(person) == null &&
      _clean(place) == null &&
      _clean(source) == null &&
      year == null &&
      month == null &&
      day == null;

  Map<String, Object?> toBody() => {
        if (_clean(text) != null) 'q': _clean(text),
        if (_clean(person) != null) 'person': _clean(person),
        if (_clean(place) != null) 'place': _clean(place),
        if (_clean(source) != null) 'source': _clean(source),
        'calendar': hijri ? 'hijri' : 'western',
        if (year != null) 'year': year,
        if (month != null) 'month': month,
        if (day != null) 'day': day,
        if (fatimidOnly) 'sections': ['fatimid'],
      };

  /// "Person: Saladin · 1187" for the results header and the browser.
  String get describe {
    final parts = <String>[
      if (_clean(text) != null) '"${_clean(text)}"',
      if (_clean(person) != null) 'Person: ${_clean(person)}',
      if (_clean(place) != null) 'Place: ${_clean(place)}',
      if (_clean(source) != null) 'Source: ${_clean(source)}',
      if (day != null || month != null || year != null)
        [
          if (day != null) '$day',
          if (month != null) 'month $month',
          if (year != null) year! < 0 ? '${-year!} ${hijri ? 'BH' : 'BCE'}' : '$year${hijri ? ' AH' : ''}',
        ].join(' '),
      if (fatimidOnly) 'Fatimid only',
    ];
    return parts.join(' · ');
  }
}

/// One search's results, oldest first, paged from the server (`search` op).
/// The results page and the event browser share it, so stepping past the
/// last loaded result fetches the next page.
class SearchResults extends ChangeNotifier {
  SearchResults(this.query);

  final SearchQuery query;
  final List<HistEvent> events = [];
  int total = 0;
  bool more = false;
  bool loading = false;
  String? error;
  String? _cursor;
  bool _started = false;

  static const pageSize = 50;

  bool get started => _started;

  Future<void> start() async {
    events.clear();
    total = 0;
    more = false;
    _cursor = null;
    _started = true;
    await _fetch();
  }

  Future<void> loadMore() async {
    if (!more || loading) return;
    await _fetch();
  }

  Future<void> _fetch() async {
    loading = true;
    error = null;
    notifyListeners();
    try {
      final res = await SyncService.instance.call({
        'op': 'search',
        ...query.toBody(),
        'limit': pageSize,
        if (_cursor != null) 'cursor': _cursor,
      });
      final list = (res['events'] as List? ?? const [])
          .map((e) => HistEvent.fromJson((e as Map).cast<String, dynamic>()));
      events.addAll(list);
      total = (res['total'] as num?)?.toInt() ?? events.length;
      more = res['more'] == true;
      _cursor = res['cursor'] as String?;
    } on ApiException catch (e) {
      error = e.error;
    } catch (_) {
      error = 'offline';
    } finally {
      loading = false;
      notifyListeners();
    }
  }
}
