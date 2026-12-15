/// A day as people here write it: 15-12-2026.
String formatDay(DateTime day) =>
    '${'${day.day}'.padLeft(2, '0')}-${'${day.month}'.padLeft(2, '0')}-'
    '${day.year}';

/// The day typed in a date field: "15-12-2026" (or with / . or spaces), or how
/// long after [from]: "14d", "1.5m" (a month is 30 days). Null when it is
/// neither, or no such day exists.
DateTime? parseTypedDay(String typed, {required DateTime from}) {
  final text = typed.trim();
  final day = RegExp(
    r'^(\d{1,2})\s*[-/. ]\s*(\d{1,2})\s*[-/. ]\s*(\d{4})$',
  ).firstMatch(text);
  if (day != null) {
    final (d, m, y) = (
      int.parse(day[1]!),
      int.parse(day[2]!),
      int.parse(day[3]!),
    );
    final read = DateTime(y, m, d);
    return read.day == d && read.month == m ? read : null;
  }
  final after = RegExp(r'^(\d+(?:\.\d+)?)\s*([dDmM])$').firstMatch(text);
  if (after == null) return null;
  final days =
      (double.parse(after[1]!) * (after[2]!.toLowerCase() == 'm' ? 30 : 1))
          .round();
  // Counted in days of the calendar, not in hours.
  return days < 1 ? null : DateTime(from.year, from.month, from.day + days);
}
