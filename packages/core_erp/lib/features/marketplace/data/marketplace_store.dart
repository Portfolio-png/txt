import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One step of what a feature does, as a picture of the app doing it.
class MarketplaceStep {
  const MarketplaceStep(this.title, this.picture);

  final String title;

  /// An asset of this package.
  final String picture;
}

/// One feature in the Marketplace (owner, 2026-12-16: "treat PM as a
/// marketplace"): a card that turns a way of working on or off.
class MarketplaceFeature {
  const MarketplaceFeature({
    required this.id,
    required this.title,
    required this.where,
    required this.about,
    required this.icon,
    this.steps = const <MarketplaceStep>[],
  });

  /// What it is kept under; never changed once shipped.
  final String id;
  final String title;

  /// Where it shows, in a word or two.
  final String where;

  /// What it does, for its information mark.
  final String about;
  final IconData icon;

  /// What it means, step by step, in pictures (owner, 2026-12-16: "show in
  /// steps what it means … in terms of photos … the way Chrome extensions
  /// are shown").
  final List<MarketplaceStep> steps;

  /// A part's Upload lists a folder on this computer (Downloads unless
  /// another is chosen), a click shows a file and the tick uploads it. Off,
  /// a part's Upload shows the order's folders and + picks files.
  static const MarketplaceFeature watchedFolder = MarketplaceFeature(
    id: 'watched_folder',
    title: 'Watched Folder',
    where: 'New Order',
    about:
        'A part\'s Upload lists the files in a folder on this computer, '
        'Downloads unless another is chosen. A click shows a file; the tick '
        'uploads it. On this computer only.',
    icon: CupertinoIcons.tray_arrow_down,
    steps: <MarketplaceStep>[
      MarketplaceStep('Turn it on', 'assets/marketplace/watched_folder_1.png'),
      MarketplaceStep(
        'Upload shows your Downloads',
        'assets/marketplace/watched_folder_2.png',
      ),
      MarketplaceStep(
        'Click a file to see it',
        'assets/marketplace/watched_folder_3.png',
      ),
      MarketplaceStep(
        'The tick uploads it to the part',
        'assets/marketplace/watched_folder_4.png',
      ),
    ],
  );

  /// Every feature, in the order the Marketplace shows them.
  static const List<MarketplaceFeature> all = <MarketplaceFeature>[
    watchedFolder,
  ];
}

/// Which Marketplace features are on, on this computer. Read once, then
/// answered at once; a feature never turned on is off.
class MarketplaceStore extends ChangeNotifier {
  MarketplaceStore({Future<SharedPreferences> Function()? prefs})
    : _prefs = prefs ?? SharedPreferences.getInstance;

  static final MarketplaceStore instance = MarketplaceStore();

  static const String prefsKey = 'linesight.marketplace.on';

  final Future<SharedPreferences> Function() _prefs;
  Set<String> _on = <String>{};
  Future<void>? _reading;

  /// Reads what is on; once, however often it is asked.
  Future<void> load() => _reading ??= _read();

  Future<void> _read() async {
    try {
      final prefs = await _prefs();
      _on = {...?prefs.getStringList(prefsKey)};
    } catch (_) {
      // Nothing could be read: everything stays off.
      _on = <String>{};
    }
    notifyListeners();
  }

  bool isOn(MarketplaceFeature feature) => _on.contains(feature.id);

  Future<void> turn(MarketplaceFeature feature, bool on) async {
    await load();
    final now = {..._on};
    on ? now.add(feature.id) : now.remove(feature.id);
    if (setEquals(now, _on)) return;
    _on = now;
    notifyListeners();
    final prefs = await _prefs();
    await prefs.setStringList(prefsKey, _on.toList()..sort());
  }

  /// Forgets what was read, so a test starts from its own preferences.
  @visibleForTesting
  void debugReset() {
    _on = <String>{};
    _reading = null;
    notifyListeners();
  }
}
