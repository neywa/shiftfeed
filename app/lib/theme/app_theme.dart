import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Bundled font families (declared in pubspec.yaml `fonts:`). Referenced by
/// name so a typo can't silently fall back to the platform font. Sans ships
/// 400/500/700; Mono ships 400/600 — the only weights the app uses.
const kFontSans = 'IBM Plex Sans';
const kFontMono = 'IBM Plex Mono';

const kRed = Color(0xFFEE0000);
const kBg = Color(0xFF0D0D0D);
const kSurface = Color(0xFF1A1A1A);
const kSurface2 = Color(0xFF242424);
const kBorder = Color(0xFF2A2A2A);
const kTextPrimary = Color(0xFFFFFFFF);
const kTextSecondary = Color(0xFF8C8C8C);
const kTextMuted = Color(0xFF555555);
const kStatusGreen = Color(0xFF00FF88);

const kLightBg = Color(0xFFFFFFFF);
const kLightSurface = Color(0xFFF5F5F5);
const kLightSurface2 = Color(0xFFEEEEEE);
const kLightBorder = Color(0xFFE0E0E0);
const kLightTextPrimary = Color(0xFF0D0D0D);
const kLightTextSecondary = Color(0xFF555555);
const kLightTextMuted = Color(0xFF999999);

bool isDark(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;

Color bgOf(BuildContext context) => isDark(context) ? kBg : kLightBg;
Color surfaceOf(BuildContext context) =>
    isDark(context) ? kSurface : kLightSurface;
Color surface2Of(BuildContext context) =>
    isDark(context) ? kSurface2 : kLightSurface2;
Color borderOf(BuildContext context) =>
    isDark(context) ? kBorder : kLightBorder;
Color textPrimaryOf(BuildContext context) =>
    isDark(context) ? kTextPrimary : kLightTextPrimary;
Color textSecondaryOf(BuildContext context) =>
    isDark(context) ? kTextSecondary : kLightTextSecondary;

/// The faintest grey: 2.08 to 2.85:1 on the app's surfaces. **Never for
/// text**, or for a small icon that carries meaning: use [textSecondaryOf],
/// which clears 4.5:1 on all of them. Only for:
/// - large empty-state and error icons (48 to 64dp);
/// - sheet grab handles;
/// - the icons of disabled controls;
/// - the unknown fix-status ring, and the last fallback of the OCP row icon.
///
/// Call it right where the colour is painted, not through a local or a
/// parameter. `test/muted_text_test.dart` holds the list of allowed uses.
Color textMutedOf(BuildContext context) =>
    isDark(context) ? kTextMuted : kLightTextMuted;

/// Link text on [surfaceOf]: the CVE detail's advisory links and its
/// "Show more". [kRed] fails as text there, at 3.84:1 on the dark surface
/// and 4.16:1 on the light one, so links get a per-theme red. Measured:
/// #FF6B6B on #1A1A1A is 6.27:1, #C62828 on #F5F5F5 is 5.16:1.
/// `test/link_color_test.dart` pins both at >= 4.5.
const kLinkDark = Color(0xFFFF6B6B);
const kLinkLight = Color(0xFFC62828);
Color linkOf(BuildContext context) => isDark(context) ? kLinkDark : kLinkLight;

/// Luminance above which text on an accent fill must be black, not white.
///
/// **This is 0.40 and not the conventional 0.5 on purpose.** The severity
/// amber (`#FFAA00`, [CveSeverity.medium]) measures 0.5001 — a 0.5 rule
/// decides it by a margin of 0.0001, so any palette tweak or rounding
/// change silently flips it to white text at a 1.91:1 contrast ratio
/// (illegible; worse than no styling at all). 0.40 clears the brightest
/// accent we actually use below it (`#FF6600`, 0.3076) by ~0.09 and amber
/// by ~0.10, so nothing sits near the boundary.
///
/// Every color the feed's filter pills pass as `selectedColor` — kRed
/// 0.1818, `#00AA44` 0.2917, `#FF6600` 0.3076 — falls below this, so they
/// all resolve to white and render exactly as they did before [onAccent]
/// existed. `test/filter_pill_test.dart` pins that.
const double kAccentLuminanceThreshold = 0.40;

/// Readable foreground for text sitting on a solid [accent] fill.
///
/// Material's `colorScheme.onSurface` doesn't cover this: it maps the
/// theme's surface colors, not the arbitrary semantic accents (severity
/// red/orange/amber/grey, release green) these controls fill with.
Color onAccent(Color accent) =>
    accent.computeLuminance() > kAccentLuminanceThreshold
        ? Colors.black
        : Colors.white;

/// Black or white, whichever has the higher WCAG contrast ratio against
/// [fill]. For a small mark whose glyph is the whole signal
/// (`CveSeverityLetter`); selected controls keep [onAccent], whose 0.40
/// threshold they are tuned around. The ratio is (L1 + 0.05) / (L2 + 0.05),
/// with black at luminance 0 and white at 1.
Color maxContrastOn(Color fill) {
  final l = fill.computeLuminance();
  final vsBlack = (l + 0.05) / 0.05;
  final vsWhite = 1.05 / (l + 0.05);
  return vsBlack >= vsWhite ? Colors.black : Colors.white;
}

double _contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  return la > lb ? (la + 0.05) / (lb + 0.05) : (lb + 0.05) / (la + 0.05);
}

/// The text colour for a small label in [accent]: a badge, a #tag, a chip.
/// The raw accents are far too faint as text (amber on its own tint is
/// 1.60:1 in the light theme), and small text needs 4.5:1.
///
/// Mixes [accent] towards black (light theme) or white (dark theme) in 5%
/// steps and returns the first colour that is at least 4.5:1 on all three
/// backgrounds such a label sits on: a 15% tint of [accent] over
/// [surfaceOf], [surfaceOf] itself, and [surface2Of]. An accent that
/// already passes comes back unchanged.
///
/// **Text only.** Fills, borders, stripes, dots and icons keep the raw
/// accent. (The sidebar's COPY chip is the one exception: its tiny icon
/// matches its label.) Text on a *solid* accent fill is [onAccent].
/// `test/accent_text_test.dart` pins this.
Color accentTextOf(BuildContext context, Color accent) {
  final surface = surfaceOf(context);
  final backgrounds = [
    Color.alphaBlend(accent.withValues(alpha: 0.15), surface),
    surface,
    surface2Of(context),
  ];
  final target = isDark(context) ? Colors.white : Colors.black;
  for (var step = 0; step < 20; step++) {
    final color = step == 0 ? accent : Color.lerp(accent, target, step / 20)!;
    if (backgrounds.every((bg) => _contrast(color, bg) >= 4.5)) return color;
  }
  return target;
}

/// Named text styles that aren't part of the Material [TextTheme].
class AppTextStyles {
  AppTextStyles._();

  /// Canonical monospace style for technical values — version numbers, CVE ids,
  /// the RevenueCat id. Deliberately sets **no color** so it inherits the
  /// ambient `DefaultTextStyle`/`TextTheme` color and works in both light and
  /// dark; call sites `.copyWith(color: ...)` when they need a specific one.
  static const TextStyle technicalLabel = TextStyle(
    fontFamily: kFontMono,
    fontSize: 12,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.2,
  );

  /// Canonical uppercase screen/route title — the AppBar title on screens
  /// pushed as routes (e.g. "CVE ALERTS", "OCP VERSIONS"). Color is inherited
  /// from the ambient AppBar `titleTextStyle` so it stays theme-correct in
  /// light and dark, same color-agnostic pattern as [technicalLabel].
  static const TextStyle screenTitle = TextStyle(
    fontFamily: kFontSans,
    fontSize: 11,
    fontWeight: FontWeight.w700,
    letterSpacing: 2,
  );

  /// Uppercase tracked mini-header that labels a body section (e.g. "SOURCES",
  /// "TOP STORIES"). Its color is theme-aware so it can't live in a const —
  /// call sites add `.copyWith(color: textSecondaryOf(context))`.
  static const TextStyle sectionLabel = TextStyle(
    fontFamily: kFontSans,
    fontSize: 10,
    letterSpacing: 2,
  );

  /// Small metadata line (timestamps, counts, hints). Same theme-aware color
  /// rule as [sectionLabel] — call sites add
  /// `.copyWith(color: textSecondaryOf(context))`.
  static const TextStyle caption = TextStyle(
    fontFamily: kFontSans,
    fontSize: 11,
  );
}

ThemeData appTheme() => ThemeData(
  brightness: Brightness.dark,
  scaffoldBackgroundColor: kBg,
  colorScheme: const ColorScheme.dark(
    primary: kRed,
    surface: kSurface,
  ),
  cardColor: kSurface,
  dividerColor: kBorder,
  textTheme: ThemeData.dark().textTheme.apply(fontFamily: kFontSans),
  appBarTheme: AppBarTheme(
    backgroundColor: kBg,
    elevation: 0,
    // Material 3 tints a bar with the primary colour (kRed) once content
    // scrolls under it. Ours keep their own background.
    scrolledUnderElevation: 0,
    surfaceTintColor: Colors.transparent,
    centerTitle: false,
    titleTextStyle: const TextStyle(
      fontFamily: kFontSans,
      color: kTextPrimary,
      fontSize: 14,
      fontWeight: FontWeight.w700,
      letterSpacing: 2.0,
    ),
    iconTheme: const IconThemeData(color: kTextSecondary),
    systemOverlayStyle: SystemUiOverlayStyle.light,
  ),
  chipTheme: ChipThemeData(
    backgroundColor: kSurface2,
    labelStyle: const TextStyle(
      color: kTextSecondary,
      fontSize: 11,
      letterSpacing: 1.0,
      fontWeight: FontWeight.w600,
    ),
    side: const BorderSide(color: kBorder),
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(4),
    ),
  ),
);

ThemeData lightTheme() => ThemeData(
  brightness: Brightness.light,
  scaffoldBackgroundColor: kLightBg,
  colorScheme: const ColorScheme.light(
    primary: kRed,
    surface: kLightSurface,
  ),
  cardColor: kLightSurface,
  dividerColor: kLightBorder,
  textTheme: ThemeData.light().textTheme.apply(fontFamily: kFontSans),
  appBarTheme: AppBarTheme(
    backgroundColor: kLightBg,
    elevation: 0,
    // Material 3 tints a bar with the primary colour (kRed) once content
    // scrolls under it. Ours keep their own background.
    scrolledUnderElevation: 0,
    surfaceTintColor: Colors.transparent,
    centerTitle: false,
    titleTextStyle: const TextStyle(
      fontFamily: kFontSans,
      color: kLightTextPrimary,
      fontSize: 14,
      fontWeight: FontWeight.w700,
      letterSpacing: 2.0,
    ),
    iconTheme: const IconThemeData(color: kLightTextSecondary),
    systemOverlayStyle: SystemUiOverlayStyle.dark,
  ),
  chipTheme: ChipThemeData(
    backgroundColor: kLightSurface2,
    labelStyle: const TextStyle(
      color: kLightTextSecondary,
      fontSize: 11,
      letterSpacing: 1.0,
      fontWeight: FontWeight.w600,
    ),
    side: const BorderSide(color: kLightBorder),
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(4),
    ),
  ),
);
