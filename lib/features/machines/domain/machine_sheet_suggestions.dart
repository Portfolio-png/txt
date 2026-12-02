import 'package:core_erp/core/app_flow_hooks.dart';

import 'machine.dart';

/// What the item sheet's machine fields offer, and the coil's and roll's
/// FEEDER, from the machines master.
///
/// Feeders — the machines in the default Feeders group — are offered only as
/// a coil's or roll's feeder (owner, 2026-12-02: "the machines from the feeder
/// group will only be visible to strip, coil and roll … wherever we have that
/// feeder make as an option"). Every other list here leaves them out: a part
/// does not run on its feeder.
MachineSheetSuggestions machineSheetSuggestionsFrom(
  Iterable<Machine> all, {
  required int? feedersGroupId,
}) {
  // Newest first, so the answer someone gave most recently is offered first.
  final everyMachine = all.toList()
    ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  bool isFeeder(Machine machine) =>
      feedersGroupId != null && machine.groupId == feedersGroupId;
  final machines = [
    for (final machine in everyMachine)
      if (!isFeeder(machine)) machine,
  ];
  MachineSheetDraft draftOf(Machine machine) => MachineSheetDraft(
    machineId: machine.id,
    assetId: machine.assetId,
    name: machine.name,
    groupId: machine.groupId,
    machineMake: machine.machineMake,
    manufacturedYear: machine.manufacturedYear,
    manufacturedOn: machine.manufacturedOn,
    feederMake: machine.feederMake,
    runningHours: machine.runningHours,
    strokesPerMinute: machine.strokesPerMinute,
    capacityKind: machine.capacityKind,
    capacityKgf: machine.capacityKgf,
    dieFeedType: machine.dieFeedType,
  );
  List<String> distinct(String Function(Machine) read) {
    final seen = <String>{};
    final values = <String>[];
    for (final machine in machines) {
      final value = read(machine).trim();
      if (value.isEmpty || !seen.add(value.toLowerCase())) continue;
      values.add(value);
    }
    return values;
  }

  final capacities = <int>{};
  for (final machine in machines) {
    final kgf = machine.capacityKgf;
    if (kgf != null && kgf > 0) capacities.add(kgf);
  }
  return MachineSheetSuggestions(
    makes: distinct((machine) => machine.machineMake),
    feederMakes: distinct((machine) => machine.feederMake),
    dieFeedTypes: distinct((machine) => machine.dieFeedType),
    names: distinct((machine) => machine.name),
    years: distinct((machine) => '${machine.manufacturedYear ?? ''}'),
    runningHours: distinct((machine) => '${machine.runningHours ?? ''}'),
    strokesPerMinute: distinct((machine) => '${machine.strokesPerMinute ?? ''}'),
    capacitiesKgf: capacities.toList(),
    // The machines themselves, for the sheet's Machine No. to pick from.
    machines: [for (final machine in machines) draftOf(machine)],
    // The coil's and roll's FEEDER picks from these — working ones only.
    feeders: [
      for (final machine in everyMachine)
        if (isFeeder(machine) && machine.status == MachineStatus.active)
          draftOf(machine),
    ],
  );
}
