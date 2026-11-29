import 'package:google_fonts/google_fonts.dart';
import 'package:material_ui/material_ui.dart';

import 'lima_tokens.dart';

/// Builds the app theme from the tokens. Material defaults are only a base: every visible widget is a Lima*
/// component that reads `context.lima`.
ThemeData buildLimaTheme([Brightness brightness = Brightness.light]) {
  final p = brightness == Brightness.dark ? LimaPalette.dark : LimaPalette.light;
  final base = ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: ColorScheme.fromSeed(seedColor: p.primary, brightness: brightness, surface: p.surface, primary: p.primary),
    scaffoldBackgroundColor: p.bg,
    extensions: [p],
  );
  TextTheme text;
  try {
    text = GoogleFonts.beVietnamProTextTheme(base.textTheme);
  } catch (_) {
    text = base.textTheme; // tests / offline first run: system font
  }
  return base.copyWith(
    textTheme: text.apply(bodyColor: p.ink, displayColor: p.ink),
    splashFactory: InkSparkle.splashFactory,
    // Stock Material screens LiMa still shows (open-source licences page) look like MoMa's: flat bar on the page
    // background, LiMa surfaces and dividers, no surface tint.
    appBarTheme: AppBarTheme(
      backgroundColor: p.bg,
      foregroundColor: p.ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
      titleTextStyle: TextStyle(fontFamily: text.titleLarge?.fontFamily, fontSize: LimaType.subTitle, fontWeight: FontWeight.w800, color: p.ink),
    ),
    cardTheme: CardThemeData(
      color: p.surface,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(LimaRadius.card)),
    ),
    dividerTheme: DividerThemeData(color: p.border, space: 1),
    listTileTheme: ListTileThemeData(iconColor: p.primary, textColor: p.ink),
    dialogTheme: DialogThemeData(backgroundColor: p.surface, surfaceTintColor: Colors.transparent),
    bottomSheetTheme: BottomSheetThemeData(backgroundColor: p.surface, surfaceTintColor: Colors.transparent),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: p.primary),
    pageTransitionsTheme: const PageTransitionsTheme(builders: {TargetPlatform.android: FadeForwardsPageTransitionsBuilder()}),
  );
}
