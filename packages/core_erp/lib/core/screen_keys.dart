import 'package:flutter/foundation.dart';

/// The keys between the app's sidebar and the screen beside it (doc 22,
/// "Keyboard path"): → or Enter on the sidebar's item goes into the screen,
/// ← or Esc at the screen's edge comes back out.
///
/// A screen that can take the keys sets [enter] while it is open; the shell
/// sets [backToSidebar]. A screen that sets nothing is not changed: the
/// sidebar leaves those keys alone.
class ScreenKeys {
  ScreenKeys._();

  /// Set by the open screen: takes the keys from the sidebar; true if it did.
  static bool Function()? enter;

  /// Set by the shell: gives the keys back to the sidebar's chosen item.
  static VoidCallback? backToSidebar;

  static DateTime? _walkedAt;

  /// The sidebar was just walked with Tab: the screen it opened leaves the
  /// keys on the sidebar, so Tab keeps walking.
  static void walked() => _walkedAt = DateTime.now();

  /// Whether a screen opening now was opened by walking the sidebar.
  static bool get walkedJustNow {
    final at = _walkedAt;
    return at != null &&
        DateTime.now().difference(at) < const Duration(seconds: 2);
  }

  @visibleForTesting
  static void reset() {
    enter = null;
    backToSidebar = null;
    _walkedAt = null;
  }
}
