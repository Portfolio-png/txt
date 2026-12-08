/// A master that can empty itself in one go (owner, 2026-12-08: "give me a
/// delete all in the clients and vendors so production can refill these with
/// new values or imports").
///
/// The server moves every record nothing names to the trash, so each can be
/// restored from the Action Center, and keeps the rest, saying why. It checks
/// [confirm] against its own phrase: a stray request deletes nothing.
///
/// Not on ClientRepository / VendorRepository themselves: test fakes
/// implement those, and none of them needs this.
abstract interface class DeletesAll {
  Future<DeleteAllResult> deleteAll(String confirm);
}

/// One record the server would not delete, and why ("named on 3 order lines").
class DeleteAllKept {
  const DeleteAllKept({required this.name, required this.reason});

  factory DeleteAllKept.fromJson(Map<String, dynamic> json) => DeleteAllKept(
    name: json['name'] as String? ?? '',
    reason: json['reason'] as String? ?? '',
  );

  final String name;
  final String reason;
}

class DeleteAllResult {
  const DeleteAllResult({required this.deleted, this.kept = const []});

  factory DeleteAllResult.fromJson(Map<String, dynamic> json) =>
      DeleteAllResult(
        deleted: (json['deleted'] as num?)?.toInt() ?? 0,
        kept: [
          for (final k in (json['kept'] as List<dynamic>? ?? const []))
            if (k is Map<String, dynamic>) DeleteAllKept.fromJson(k),
        ],
      );

  final int deleted;
  final List<DeleteAllKept> kept;
}

/// The phrases the server checks (modules/clients|vendors/operations.js).
const String kDeleteAllClientsPhrase = 'DELETE ALL CLIENTS';
const String kDeleteAllVendorsPhrase = 'DELETE ALL VENDORS';
