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
    pageTransitionsTheme: const PageTransitionsTheme(builders: {TargetPlatform.android: FadeForwardsPageTransitionsBuilder()}),
  );
}
