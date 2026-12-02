import 'machine.dart';

/// How a machine's status is shown (owner, 2026-12-02): green ACTIVE, camel
/// yellow STALLED, orange MAINTENANCE, red DECOMMISSIONED.
enum ShownMachineStatus { active, stalled, maintenance, decommissioned }

/// A machine's status as the Machines screen shows it: the colour's name, why
/// (the hover), and its total running hours.
class MachineStatusView {
  const MachineStatusView({
    required this.status,
    required this.reason,
    this.totalHours,
  });

  final ShownMachineStatus status;

  /// What the hover says — for a stalled machine, why it is stalled.
  final String reason;

  /// Running hours a day × the days from its date of manufacture to
  /// yesterday. Null when either is not known.
  final int? totalHours;

  String get label => status.name.toUpperCase();
}

/// Running hours a day × the days from the date of manufacture till
/// yesterday (owner, 2026-12-02). Null without both: a year alone is not a
/// date, and making it 1 January would invent the answer.
int? totalRunningHours(Machine machine, {DateTime? today}) {
  final perDay = machine.runningHours;
  final made = DateTime.tryParse(machine.manufacturedOn ?? '');
  if (perDay == null || perDay <= 0 || made == null) return null;
  final now = today ?? DateTime.now();
  final start = DateTime.utc(made.year, made.month, made.day);
  final end = DateTime.utc(now.year, now.month, now.day);
  // From the day it was made up to and including yesterday.
  final days = end.difference(start).inDays;
  if (days <= 0) return 0;
  return perDay * days;
}

/// "48,200 h".
String formatHours(int hours) {
  final digits = hours.toString();
  final out = StringBuffer();
  for (var i = 0; i < digits.length; i += 1) {
    if (i > 0 && (digits.length - i) % 3 == 0) out.write(',');
    out.write(digits[i]);
  }
  return '$out h';
}

/// Running hours as a span of time, for a pill too narrow for "48,200 h"
/// (owner, 2026-12-02: "use abbreviation like 3Y2M1D"): 24 hours a day, 30-day
/// months, 365-day years; a part that is zero is left out. Under a day it is
/// the hours ("15H").
String compactRunningTime(int hours) {
  if (hours < 24) return '${hours}H';
  var days = hours ~/ 24;
  final years = days ~/ 365;
  days -= years * 365;
  final months = days ~/ 30;
  days -= months * 30;
  final out = StringBuffer();
  if (years > 0) out.write('${years}Y');
  if (months > 0) out.write('${months}M');
  if (days > 0) out.write('${days}D');
  return out.isEmpty ? '0D' : out.toString();
}

/// The status to show. An active machine that no part is assigned to is
/// STALLED — it is ready and nothing runs on it. [partsAssigned] is null while
/// the parts are not loaded: then nothing is called stalled on a guess.
MachineStatusView machineStatusView(
  Machine machine, {
  required int? partsAssigned,
  DateTime? today,
}) {
  final total = totalRunningHours(machine, today: today);
  final hours = total == null
      ? (machine.runningHours != null && machine.runningHours! > 0
            ? 'Add the date of manufacture to see its total running hours.'
            : null)
      : '${machine.runningHours} h a day since ${_dmy(machine.manufacturedOn!)} '
            '= ${formatHours(total)} to yesterday.';
  String withHours(String why) => hours == null ? why : '$why\n$hours';
  switch (machine.status) {
    case MachineStatus.maintenance:
      return MachineStatusView(
        status: ShownMachineStatus.maintenance,
        reason: withHours('Under maintenance.'),
        totalHours: total,
      );
    case MachineStatus.decommissioned:
      return MachineStatusView(
        status: ShownMachineStatus.decommissioned,
        reason: withHours('Decommissioned — no longer in use.'),
        totalHours: total,
      );
    case MachineStatus.active:
      if (partsAssigned == 0) {
        return MachineStatusView(
          status: ShownMachineStatus.stalled,
          reason: withHours('Stalled — no part assigned to it.'),
          totalHours: total,
        );
      }
      return MachineStatusView(
        status: ShownMachineStatus.active,
        reason: withHours(
          partsAssigned == null
              ? 'Active.'
              : 'Active — $partsAssigned part${partsAssigned == 1 ? '' : 's'} assigned.',
        ),
        totalHours: total,
      );
  }
}

String _dmy(String iso) {
  final d = DateTime.tryParse(iso);
  if (d == null) return iso;
  return '${d.day.toString().padLeft(2, '0')}/'
      '${d.month.toString().padLeft(2, '0')}/${d.year}';
}
