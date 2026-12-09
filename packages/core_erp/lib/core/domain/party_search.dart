/// Search matching for the party masters (clients, vendors).
///
/// [query] is what the person typed. A field matches when it contains the
/// query with case and runs of spaces ignored. Numbers are matched a second
/// way, with every space, dash, dot and slash dropped from both sides, so a
/// phone typed "98200 12345" finds "9820012345" and "+91-98200-12345", and a
/// GST typed in pieces still finds the whole number.
bool partySearchMatches(Iterable<String> fields, String query) {
  final words = _words(query);
  if (words.isEmpty) return true;
  final compactQuery = _compact(query);
  final compactUseful = compactQuery.length >= 3;
  for (final field in fields) {
    if (field.isEmpty) continue;
    if (_words(field).contains(words)) return true;
    if (compactUseful && _compact(field).contains(compactQuery)) return true;
  }
  return false;
}

String _words(String value) =>
    value.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

String _compact(String value) =>
    value.toLowerCase().replaceAll(RegExp(r'[\s\-./+()]'), '');
