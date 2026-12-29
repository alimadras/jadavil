import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/services/sync_service.dart';

/// The reader's request for the gated Fatimid history section, as the
/// server tells it. It never carries the ITS ID or TR number: those go to
/// the server once, in [FatimidService.request], and never come back.
class FatimidAccess {
  const FatimidAccess({
    required this.status,
    this.alumnus = false,
    this.submittedAt,
    this.reviewedAt,
    this.note,
    this.canRequest = true,
  });

  /// none | pending | approved | rejected | revoked
  final String status;
  final bool alumnus;
  final DateTime? submittedAt, reviewedAt;

  /// The editor's reason, when a request was turned down or access ended.
  final String? note;

  /// False while the server is not ready to take requests.
  final bool canRequest;

  bool get approved => status == 'approved';
  bool get pending => status == 'pending';

  factory FatimidAccess.fromJson(Map<String, dynamic> j) => FatimidAccess(
        status: j['status'] as String? ?? 'none',
        alumnus: j['alumnus'] == true,
        submittedAt: DateTime.tryParse(j['submitted_at'] as String? ?? ''),
        reviewedAt: DateTime.tryParse(j['reviewed_at'] as String? ?? ''),
        note: j['note'] as String?,
        canRequest: j['can_request'] != false,
      );
}

/// Format checks shown in the form, mirroring the server's.
class FatimidRules {
  static final its = RegExp(r'^[0-9]{8}$');
  static final tr = RegExp(r'^[A-Za-z0-9][A-Za-z0-9/ -]{0,19}$');
  static const noteMax = 500;
}

class FatimidService {
  FatimidService._();
  static final FatimidService instance = FatimidService._();

  Future<FatimidAccess> status() async {
    final b = await SyncService.instance.call({'op': 'fatimidAccess'});
    return FatimidAccess.fromJson((b['access'] as Map).cast());
  }

  /// Send a request. The numbers are passed straight through: nothing here
  /// keeps them, and the page clears its fields once this returns.
  Future<FatimidAccess> request({
    required String itsId,
    required bool alumnus,
    String? trNo,
    String? note,
  }) async {
    final b = await SyncService.instance.call({
      'op': 'requestFatimidAccess',
      'its_id': itsId,
      'alumnus': alumnus,
      if (alumnus) 'tr_no': trNo,
      if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
    });
    await AuthService.instance.applyServerUser(b['user']);
    return FatimidAccess.fromJson((b['access'] as Map).cast());
  }

  /// Cancel a request, or give up access. The server deletes the numbers.
  Future<FatimidAccess> withdraw() async {
    final b = await SyncService.instance.call({'op': 'withdrawFatimidAccess'});
    await AuthService.instance.applyServerUser(b['user']);
    return FatimidAccess.fromJson((b['access'] as Map).cast());
  }
}
