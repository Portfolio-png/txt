import 'package:flutter/material.dart';

class SoftErpTheme {
  // The palette every colour token below reads. Light by default; the app's
  // PaperThemeMode swaps it (see Docs/architecture/17-dark-mode.md). Tokens
  // are getters, not consts, so a widget picks the new value on its next
  // build — which is why a token cannot sit inside a `const` expression.
  static SoftErpPalette _p = SoftErpPalette.light;
  static SoftErpPalette get palette => _p;
  static bool get isDark => identical(_p, SoftErpPalette.dark);
  static void usePalette(SoftErpPalette palette) => _p = palette;

  /// A one-off colour written for the light look, made to work on either.
  ///
  /// Light: returned as is, so a screen moved onto this looks exactly as
  /// before. Dark: its lightness is turned over along [_darkLightness] while
  /// hue stays, so a pale tint becomes a deep surface of the same hue, slate
  /// text becomes light text, and a strong accent stays recognisable.
  /// Translucent colours (shadows, scrims, glass) are left alone: they
  /// darken or lighten whatever is under them, which is already right.
  ///
  /// For colours with a role, prefer the named token; this is for the long
  /// tail of literals (Docs/architecture/17-dark-mode.md, step 2).
  static Color adapt(Color light) {
    if (!isDark || light.a < 0.88) return light;
    return _adapted.putIfAbsent(light.toARGB32(), () => _toDark(light));
  }

  /// [adapt] for a fill (a panel, card, chip, button, gradient stop). Only a
  /// LIGHT fill goes dark. A fill that is already dark (a deliberate dark
  /// card) or a strong mid tone (a red delete button, a status badge) stays
  /// as it is, so the white text drawn on it keeps reading.
  static Color adaptFill(Color light) {
    if (!isDark || light.a < 0.88) return light;
    if (HSLColor.fromColor(light).lightness < 0.65) return light;
    return adapt(light);
  }

  /// [adapt] for ink (text, icons, foregrounds). Only dark and mid-tone ink
  /// turns light. Ink that is already light was written for a dark or
  /// coloured fill, which [adaptFill] keeps, so it stays as it is.
  ///
  /// Ink never ends darker than [_inkFloor]: the lightness curve turns a
  /// mid-tone colour (a violet or blue icon at lightness ~0.6) DOWN, which is
  /// right for a fill and wrong for ink, which then sinks into the dark card.
  static Color adaptInk(Color light) {
    if (!isDark || light.a < 0.88) return light;
    if (HSLColor.fromColor(light).lightness > 0.7) return light;
    return _inked.putIfAbsent(light.toARGB32(), () {
      final hsl = HSLColor.fromColor(adapt(light));
      return hsl.lightness >= _inkFloor
          ? hsl.toColor()
          : hsl.withLightness(_inkFloor).toColor();
    });
  }

  static const double _inkFloor = 0.75;
  static final Map<int, Color> _inked = <int, Color>{};

  static final Map<int, Color> _adapted = <int, Color>{};

  static Color _toDark(Color c) {
    final hsl = HSLColor.fromColor(c);
    final l = hsl.lightness;
    // Very pale tints are near-white with a hint of hue: keep the hint, not
    // the saturation, or every light-blue panel turns into vivid navy.
    final s = l > 0.85 ? hsl.saturation * 0.35 : hsl.saturation;
    return hsl
        .withLightness(_darkLightness(l))
        .withSaturation(s.clamp(0.0, 1.0))
        .toColor();
  }

  /// Light-look lightness → dark-look lightness. Monotonic and falling:
  /// white lands near the dark card surface, near-black text near the dark
  /// text colour, and mid tones are pushed up so text drawn in them still
  /// reads on a dark surface.
  static double _darkLightness(double l) {
    const points = <(double, double)>[
      (0.00, 0.93),
      (0.25, 0.86),
      (0.40, 0.74),
      (0.50, 0.66),
      (0.60, 0.52),
      (0.80, 0.27),
      (0.90, 0.19),
      (0.97, 0.155),
      (1.00, 0.14),
    ];
    for (var i = 1; i < points.length; i++) {
      final (x1, y1) = points[i];
      if (l <= x1) {
        final (x0, y0) = points[i - 1];
        final t = (l - x0) / (x1 - x0);
        return y0 + (y1 - y0) * t;
      }
    }
    return points.last.$2;
  }

  // Barcodes and QR codes are read off the screen by scanners, and many cannot
  // read light bars on dark. So they never follow the palette: dark bars, on
  // white paper. barcodeBackground is null in light (the code sits on its
  // card, as it always has) and white in dark.
  static const Color barcodeInk = Color(0xFF111827);
  static const Color barcodePaper = Color(0xFFFFFFFF);
  static Color? get barcodeBackground => isDark ? barcodePaper : null;

  // The fill of every text field the app theme draws.
  static Color get inputFill => _p.inputFill;

  // Border round a success-tinted (selected / done) chip.
  static Color get successBorder => _p.successBorder;

  // Sidebar: an unselected tile, and an open drawer behind its tiles.
  static Color get navTile => _p.navTile;

  // Sidebar: a tile inside an open drawer, a step above the drawer.
  static Color get navTileRaised => _p.navTileRaised;

  // Sidebar: the round chevron chip on an unselected tile.
  static Color get navTileChip => _p.navTileChip;

  // Frosted controls over the shell gradient (search box).
  static Color get glassFill => _p.glassFill;

  // A lighter frost over the gradient (account chip).
  static Color get glassChip => _p.glassChip;

  // Edge of a frosted control.
  static Color get glassBorder => _p.glassBorder;

  // Behind initials in an avatar.
  static Color get avatarSurface => _p.avatarSurface;

  static Color get canvas => _p.canvas;
  static Color get canvasAlt => _p.canvasAlt;
  static Color get shellSurface => _p.shellSurface;
  static Color get cardSurface => _p.cardSurface;
  static Color get cardSurfaceAlt => _p.cardSurfaceAlt;
  static Color get sectionSurface => _p.sectionSurface;
  static Color get border => _p.border;
  static Color get borderStrong => _p.borderStrong;
  static Color get textPrimary => _p.textPrimary;
  static Color get textSecondary => _p.textSecondary;
  // Placeholders, separators and anything greyed out — a step lighter than
  // textSecondary so an empty value never reads as an entered one.
  static Color get textMuted => _p.textMuted;
  static Color get accent => _p.accent;
  static Color get accentDark => _p.accentDark;
  static Color get accentDeeper => _p.accentDeeper;

  /// [accent] as TEXT or an icon on a surface (D2). Light: the same colour.
  /// Dark: lighter, because the fill [accent] must stay deep enough to carry
  /// white text, and that same colour reads only ~3.8:1 as text on a dark card.
  static Color get accentInk => _p.accentInk;

  /// [accentDark] as text or an icon on a surface; see [accentInk].
  static Color get accentDarkInk => _p.accentDarkInk;

  /// A see-through lift over the page (filter toolbars). Light: half white.
  /// Dark: a faint white, because half white over a dark page is a grey band.
  static Color get veil => _p.veil;
  static Color get accentSoft => _p.accentSoft;
  static Color get accentSurface => _p.accentSurface;
  static Color get successBg => _p.successBg;
  static Color get successText => _p.successText;

  static Color get warningBg => _p.warningBg;
  static Color get warningText => _p.warningText;
  static Color get warningBorder => _p.warningBorder;
  static Color get infoBg => _p.infoBg;
  static Color get infoText => _p.infoText;
  static Color get dangerBg => _p.dangerBg;
  static Color get dangerText => _p.dangerText;
  // --- Entity kind ---------------------------------------------------------
  // Distinguishes a base item from a spawned variant ("basic item") wherever
  // the two appear in one list — combination groups, inventory sets, pickers.
  // Deliberately blue vs teal rather than reusing success green or warning
  // amber, which already carry status meaning in those same lists.
  static Color get entityItem => _p.entityItem;
  static Color get entityItemBg => _p.entityItemBg;
  static Color get entityItemBorder => _p.entityItemBorder;
  static Color get entityVariant => _p.entityVariant;
  static Color get entityVariantBg => _p.entityVariantBg;
  static Color get entityVariantBorder => _p.entityVariantBorder;

  static const Color draftRowEdgeTint = Color(0x146366F1);
  static const Color notStartedRowEdgeTint = Color(0x14D08A2A);
  static const Color inProgressRowEdgeTint = Color(0x143F74E0);
  static const Color completedRowEdgeTint = Color(0x1417A85C);
  static const Color delayedRowEdgeTint = Color(0x17D35A5A);

  // Small chrome inside a card: chips, tags, state badges, icon tiles.
  static const double radiusXs = 6;
  static const double radiusSm = 12;
  // Every field and button the app theme draws (inputs, text/outlined/filled
  // buttons) — named so a hand-built control can match them.
  static const double radiusControl = 14;
  static const double radiusMd = 18;
  static const double radiusLg = 24;
  static const double radiusXl = 30;

  static LinearGradient get accentGradient => LinearGradient(
    colors: [accent, accentDark],
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
  );

  // --- Part tabs -----------------------------------------------------------
  // One per part open on the item sheet, taken in turn: the tab and the frame
  // round the sheet are drawn in the part's colour, so landing on another
  // part by mistake shows at once. Ordered by the four distinct identities:
  // Blue (#4285F4), Yellow (#FBBC05), Red (#EA4335), Green (#34A853), each
  // ranging smoothly from light luminous highlight through intermediate shades
  // to deep grounding dark.
  static const List<LinearGradient> partTabGradients = <LinearGradient>[
    // 1. Blue (#4285F4) ranging light to dark
    LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        Color(0xFF8AB4F8), // light luminous blue
        Color(0xFF669DF6), // intermediate mid-light
        Color(0xFF4285F4), // base vibrant blue (#4285F4)
        Color(0xFF1A73E8), // intermediate mid-dark
        Color(0xFF174EA6), // deep dark royal blue
      ],
      stops: [0.0, 0.25, 0.50, 0.75, 1.0],
    ),
    // 2. Yellow (#FBBC05) ranging light to dark
    LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        Color(0xFFFDE293), // light luminous gold
        Color(0xFFFDD663), // intermediate mid-light
        Color(0xFFFBBC05), // base vibrant yellow (#FBBC05)
        Color(0xFFF29900), // intermediate rich amber
        Color(0xFFE37400), // deep dark warm amber
      ],
      stops: [0.0, 0.25, 0.50, 0.75, 1.0],
    ),
    // 3. Red (#EA4335) ranging light to dark
    LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        Color(0xFFF6AEA9), // light luminous coral/rose
        Color(0xFFEE675C), // intermediate mid-light
        Color(0xFFEA4335), // base vibrant red (#EA4335)
        Color(0xFFD93025), // intermediate deep crimson
        Color(0xFFA50E0E), // deep dark ruby
      ],
      stops: [0.0, 0.25, 0.50, 0.75, 1.0],
    ),
    // 4. Green (#34A853) ranging light to dark
    LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        Color(0xFFA8DAB5), // light luminous mint
        Color(0xFF5BB974), // intermediate mid-light
        Color(0xFF34A853), // base vibrant green (#34A853)
        Color(0xFF1E8E3E), // intermediate deep emerald
        Color(0xFF0D652D), // deep dark forest
      ],
      stops: [0.0, 0.25, 0.50, 0.75, 1.0],
    ),
  ];

  // Clean, neutral elevation system: soft surfaces without glow haze.
  // On a dark surface a tinted haze reads as glow, so dark shadows are plain
  // black and a little stronger.
  static List<BoxShadow> get insetShadow =>
      isDark ? _darkInsetShadow : _lightInsetShadow;
  static List<BoxShadow> get raisedShadow =>
      isDark ? _darkRaisedShadow : _lightRaisedShadow;
  static List<BoxShadow> get subtleShadow =>
      isDark ? _darkSubtleShadow : _lightSubtleShadow;

  static const List<BoxShadow> _lightInsetShadow = <BoxShadow>[
    BoxShadow(color: Color(0x0C000000), blurRadius: 6, offset: Offset(0, 2)),
  ];
  static const List<BoxShadow> _lightRaisedShadow = <BoxShadow>[
    BoxShadow(color: Color(0x0E7480C3), blurRadius: 22, offset: Offset(0, 10)),
  ];
  static const List<BoxShadow> _lightSubtleShadow = <BoxShadow>[
    BoxShadow(color: Color(0x0A818CD1), blurRadius: 16, offset: Offset(0, 6)),
  ];
  static const List<BoxShadow> _darkInsetShadow = <BoxShadow>[
    BoxShadow(color: Color(0x33000000), blurRadius: 6, offset: Offset(0, 2)),
  ];
  static const List<BoxShadow> _darkRaisedShadow = <BoxShadow>[
    BoxShadow(color: Color(0x40000000), blurRadius: 22, offset: Offset(0, 10)),
  ];
  static const List<BoxShadow> _darkSubtleShadow = <BoxShadow>[
    BoxShadow(color: Color(0x33000000), blurRadius: 16, offset: Offset(0, 6)),
  ];

  static BoxDecoration surfaceDecoration({
    Color? color,
    double radius = radiusMd,
    bool elevated = true,
    bool strongBorder = false,
    bool showBorder = true,
  }) {
    return BoxDecoration(
      color: color ?? cardSurface,
      borderRadius: BorderRadius.circular(radius),
      border: showBorder
          ? Border.all(color: strongBorder ? borderStrong : border)
          : null,
      boxShadow: elevated ? raisedShadow : subtleShadow,
    );
  }
}

/// One value per colour token of [SoftErpTheme]. Light and dark are designed
/// as pairs: a text colour and the surfaces it sits on change together, so
/// text stays readable in both (pinned by soft_erp_palette_test.dart).
class SoftErpPalette {
  const SoftErpPalette({
    required this.canvas,
    required this.canvasAlt,
    required this.shellSurface,
    required this.cardSurface,
    required this.cardSurfaceAlt,
    required this.sectionSurface,
    required this.border,
    required this.borderStrong,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.accent,
    required this.accentDark,
    required this.accentDeeper,
    required this.accentInk,
    required this.accentDarkInk,
    required this.veil,
    required this.accentSoft,
    required this.accentSurface,
    required this.successBg,
    required this.successText,
    required this.warningBg,
    required this.warningText,
    required this.warningBorder,
    required this.infoBg,
    required this.infoText,
    required this.dangerBg,
    required this.dangerText,
    required this.entityItem,
    required this.entityItemBg,
    required this.entityItemBorder,
    required this.entityVariant,
    required this.entityVariantBg,
    required this.entityVariantBorder,
    required this.inputFill,
    required this.successBorder,
    required this.navTile,
    required this.navTileRaised,
    required this.navTileChip,
    required this.glassFill,
    required this.glassChip,
    required this.glassBorder,
    required this.avatarSurface,
  });

  final Color canvas;
  final Color canvasAlt;
  final Color shellSurface;
  final Color cardSurface;
  final Color cardSurfaceAlt;
  final Color sectionSurface;
  final Color border;
  final Color borderStrong;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color accent;
  final Color accentDark;
  final Color accentDeeper;
  final Color accentInk;
  final Color accentDarkInk;
  final Color veil;
  final Color accentSoft;
  final Color accentSurface;
  final Color successBg;
  final Color successText;
  final Color warningBg;
  final Color warningText;
  final Color warningBorder;
  final Color infoBg;
  final Color infoText;
  final Color dangerBg;
  final Color dangerText;
  final Color entityItem;
  final Color entityItemBg;
  final Color entityItemBorder;
  final Color entityVariant;
  final Color entityVariantBg;
  final Color entityVariantBorder;
  final Color inputFill;
  final Color successBorder;
  final Color navTile;
  final Color navTileRaised;
  final Color navTileChip;
  final Color glassFill;
  final Color glassChip;
  final Color glassBorder;
  final Color avatarSurface;

  /// Paper's look before dark mode: these values must never drift, or light
  /// mode changes under everyone.
  static const SoftErpPalette light = SoftErpPalette(
    canvas: Color(0xFFE8E8F0),
    canvasAlt: Color(0xFFA7B9F9),
    shellSurface: Color(0xFFF8F9FD),
    cardSurface: Color(0xFFFFFFFF),
    cardSurfaceAlt: Color(0xFFF7F7FB),
    sectionSurface: Color(0xFFF6F7FB),
    border: Color(0xFFE6E8F4),
    borderStrong: Color(0xFFDDE0F0),
    textPrimary: Color(0xFF303646),
    textSecondary: Color(0xFF6C7386),
    textMuted: Color(0xFF94A3B8),
    accent: Color(0xFF5E49E6),
    accentDark: Color(0xFF4F43E8),
    accentDeeper: Color(0xFF4740B7),
    accentInk: Color(0xFF5E49E6),
    accentDarkInk: Color(0xFF4F43E8),
    veil: Color(0x80FFFFFF),
    accentSoft: Color(0xFFECEBFF),
    accentSurface: Color(0xFFF1EEFF),
    successBg: Color(0xFFEAF8EE),
    successText: Color(0xFF0F8B45),
    warningBg: Color(0xFFFFF6E9),
    warningText: Color(0xFF946200),
    warningBorder: Color(0xFFFDE68A),
    infoBg: Color(0xFFEBF2FF),
    infoText: Color(0xFF2E57C7),
    dangerBg: Color(0xFFFDEDEE),
    dangerText: Color(0xFFC62828),
    entityItem: Color(0xFF2E57C7),
    entityItemBg: Color(0xFFEBF2FF),
    entityItemBorder: Color(0xFFC7D6F5),
    entityVariant: Color(0xFF0D7C86),
    entityVariantBg: Color(0xFFE4F5F7),
    entityVariantBorder: Color(0xFFB6E2E7),
    inputFill: Color(0xFFF8F7FC),
    successBorder: Color(0xFF9DD8A4),
    navTile: Color(0xFFEFEFF2),
    navTileRaised: Color(0xFFFFFFFF),
    navTileChip: Color(0xFFE3E6FB),
    glassFill: Color(0xCCFFFFFF),
    glassChip: Color(0x6EFFFFFF),
    glassBorder: Color(0x40FFFFFF),
    avatarSurface: Color(0xFFD9DCEC),
  );

  static const SoftErpPalette dark = SoftErpPalette(
    canvas: Color(0xFF14161D),
    canvasAlt: Color(0xFF252B48),
    shellSurface: Color(0xFF1A1D26),
    cardSurface: Color(0xFF222631),
    cardSurfaceAlt: Color(0xFF1E222C),
    sectionSurface: Color(0xFF1C2029),
    border: Color(0xFF323847),
    borderStrong: Color(0xFF3D4456),
    textPrimary: Color(0xFFE6E8EF),
    textSecondary: Color(0xFFA3AABB),
    textMuted: Color(0xFF6B7385),
    accent: Color(0xFF7C6CF2),
    accentDark: Color(0xFF6E5DE8),
    accentDeeper: Color(0xFFB9AFFB),
    accentInk: Color(0xFFA99CFF),
    accentDarkInk: Color(0xFF9D90F7),
    veil: Color(0x0AFFFFFF),
    accentSoft: Color(0xFF2C2752),
    accentSurface: Color(0xFF262245),
    successBg: Color(0xFF13301F),
    successText: Color(0xFF4ADE80),
    warningBg: Color(0xFF33280F),
    warningText: Color(0xFFF5B84A),
    warningBorder: Color(0xFF6B5418),
    infoBg: Color(0xFF15233F),
    infoText: Color(0xFF7FA6F5),
    dangerBg: Color(0xFF3A1A1D),
    dangerText: Color(0xFFF2777A),
    entityItem: Color(0xFF7FA6F5),
    entityItemBg: Color(0xFF15233F),
    entityItemBorder: Color(0xFF2A4170),
    entityVariant: Color(0xFF4FC3CC),
    entityVariantBg: Color(0xFF0F2E32),
    entityVariantBorder: Color(0xFF1E5157),
    inputFill: Color(0xFF1E222C),
    successBorder: Color(0xFF1F5C35),
    navTile: Color(0xFF262A35),
    navTileRaised: Color(0xFF282C38),
    navTileChip: Color(0xFF3A3F52),
    glassFill: Color(0xCC222631),
    glassChip: Color(0x6E222631),
    glassBorder: Color(0x1FFFFFFF),
    avatarSurface: Color(0xFF3A4050),
  );
}
