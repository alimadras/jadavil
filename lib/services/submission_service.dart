import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/sync_service.dart';

/// A reader's submitted event as `mySubmissions` lists it.
class Submission {
  const Submission({
    required this.id,
    required this.title,
    required this.state,
    this.year,
    this.month,
    this.day,
    this.place,
    this.eventId,
    this.note,
  });

  final int id;
  final String title;

  /// waiting | published | rejected | removed
  final String state;
  final int? year, month, day;
  final String? place;
  final int? eventId;
  final String? note;

  factory Submission.fromJson(Map<String, dynamic> j) => Submission(
        id: (j['id'] as num).toInt(),
        title: j['title'] as String? ?? '',
        state: j['state'] as String? ?? 'waiting',
        year: (j['year'] as num?)?.toInt(),
        month: (j['month'] as num?)?.toInt(),
        day: (j['day'] as num?)?.toInt(),
        place: j['place'] as String?,
        eventId: (j['event_id'] as num?)?.toInt(),
        note: j['note'] as String?,
      );
}

class SubmissionService {
  SubmissionService._();
  static final SubmissionService instance = SubmissionService._();

  /// Send a new event. [body] carries client_id (so a retry is the same
  /// submission), category, title, summary, date, place, people, sources.
  /// Returns the points it earned.
  Future<int> submit(Map<String, Object?> body) async {
    final b = await SyncService.instance.call({'op': 'submitEvent', ...body});
    if (b['user'] is Map) await AuthService.instance.applyServerUser(b['user']);
    return (b['points'] as num?)?.toInt() ?? 0;
  }

  Future<List<Submission>> mine() async {
    final b = await SyncService.instance.call({'op': 'mySubmissions'});
    return [for (final j in (b['items'] as List? ?? const [])) Submission.fromJson((j as Map).cast())];
  }
}
