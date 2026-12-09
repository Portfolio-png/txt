import 'queued_save.dart';

/// Whether two ids name the same record (Q3). A record made on this computer
/// goes by its temp id (negative) until the server numbers it, and by the
/// server's id after; a screen opened before the send still holds the temp
/// id while the copy already holds the server's. Compared raw, a record met
/// itself in a "same name already exists" check and was refused.
extension SameRecord on QueuedSave {
  Future<bool> sameRecord(int? a, int? b) async {
    if (a == null || b == null) return false;
    if (a == b) return true;
    return (await keyOf(a) ?? a) == (await keyOf(b) ?? b);
  }
}
