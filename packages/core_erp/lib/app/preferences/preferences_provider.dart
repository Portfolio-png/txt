import 'package:flutter/foundation.dart';
import '../../core/services/config_service.dart';
import '../../core/workspace/workspace_store.dart';

/// The workspace's module switches, as the screens read them.
///
/// The answers come from [ConfigService], which lays the server's workspace
/// type (doc 19) over the built-in switches. When that type changes — a super
/// admin sets it, and every signed-in computer hears — this notifies, so a
/// screen that reads a switch redraws. With no workspace type applied (an app
/// that never asks for one) the answers are the built-in ones, unchanged.
class PreferencesProvider extends ChangeNotifier {
  PreferencesProvider({Listenable? workspace})
    : _workspace = workspace ?? WorkspaceStore.instance {
    _workspace.addListener(notifyListeners);
  }

  final Listenable _workspace;

  bool get maintainStocks =>
      ConfigService.instance.isModuleEnabled('inventory');
  bool get enableTrading => ConfigService.instance.isModuleEnabled('trading');
  bool get enableManufacturing =>
      ConfigService.instance.isModuleEnabled('production');
  bool get enableServiceMode => ConfigService.instance.isModuleEnabled('jobs');

  // None of the four can be set from a computer: they follow the workspace
  // type, which is set once on the server (Settings › Modules). These stay
  // for the challan app's settings dialog, whose switches still call them.
  void toggleMaintainStocks(bool value) {
    notifyListeners();
  }

  void toggleTrading(bool value) {
    notifyListeners();
  }

  void toggleManufacturing(bool value) {
    notifyListeners();
  }

  void toggleServiceMode(bool value) {
    notifyListeners();
  }

  @override
  void dispose() {
    _workspace.removeListener(notifyListeners);
    super.dispose();
  }
}
