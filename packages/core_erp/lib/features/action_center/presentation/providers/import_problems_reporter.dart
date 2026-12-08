import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

import '../../../../core/widgets/party_import_dialog.dart';
import 'action_center_provider.dart';

/// What an import dialog calls with the rows it could not save, so they show
/// in the Action Center. Null where the app has no Action Center (the dialog
/// then keeps them on screen only). [kind] is `clients` or `vendors`.
PartyImportProblemsReporter? importProblemsReporter(
  BuildContext context, {
  required String kind,
}) {
  final ActionCenterProvider actionCenter;
  try {
    actionCenter = context.read<ActionCenterProvider>();
  } on ProviderNotFoundException {
    return null;
  }
  return (fileName, problems) => actionCenter.recordImportProblems(
    kind: kind,
    fileName: fileName,
    problems: problems,
  );
}
