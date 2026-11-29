import 'package:material_ui/material_ui.dart';

/// LiMa design tokens: the ONLY place colours, type, spacing, radii, shadows and motion are defined
/// (approved design, canvas "LiMa", boards Main + Components). Screens and components read them through
/// `context.lima` (palette for the active brightness) and the static scales below.
class LimaPalette extends ThemeExtension<LimaPalette> {
  const LimaPalette({
    required this.bg,
    required this.surface,
    required this.surface2,
    required this.border,
    required this.ink,
    required this.muted,
    required this.primary,
    required this.primaryInk,
    required this.primarySoft,
    required this.accent,
    required this.success,
    required this.up,
    required this.down,
    required this.danger,
    required this.warning,
    required this.shadow,
    required this.blobWarm,
    required this.blobViolet,
  });

  final Color bg;
  final Color surface;
  final Color surface2;
  final Color border;
  final Color ink;
  final Color muted;
  final Color primary;
  final Color primaryInk;
  final Color primarySoft;
  final Color accent;
  final Color success;
  final Color up;
  final Color down;
  final Color danger;
  final Color warning;
  final Color shadow;
  final Color blobWarm;
  final Color blobViolet;

  static const light = LimaPalette(
    bg: Color(0xFFFFF7F2),
    surface: Color(0xFFFFFFFF),
    surface2: Color(0xFFF3EEFF),
    border: Color(0xFFEDE4DD),
    ink: Color(0xFF1B1630),
    muted: Color(0xFF5E5873),
    primary: Color(0xFF6D43F0),
    primaryInk: Color(0xFF4F2BC9),
    primarySoft: Color(0xFFF3EEFF),
    accent: Color(0xFFFF5C7A),
    success: Color(0xFF1F9D55),
    up: Color(0xFF1F7A45),
    down: Color(0xFFA32A4B),
    danger: Color(0xFFD93654),
    warning: Color(0xFFE08A00),
    shadow: Color(0x0D1B1630), // ink 5 %: a soft lift, never a second slab
    blobWarm: Color(0x1AFF7A6B),
    blobViolet: Color(0x149B5CFF),
  );

  static const dark = LimaPalette(
    bg: Color(0xFF120F1F),
    surface: Color(0xFF1C1830),
    surface2: Color(0xFF262040),
    border: Color(0xFF2E2850),
    ink: Color(0xFFF4F1FF),
    muted: Color(0xFFB7AFD3),
    primary: Color(0xFFA68BFF),
    primaryInk: Color(0xFFC9B8FF),
    primarySoft: Color(0xFF2E2850),
    accent: Color(0xFFFF8299),
    success: Color(0xFF3DD68C),
    up: Color(0xFF3DD68C),
    down: Color(0xFFFF8299),
    danger: Color(0xFFFF6B81),
    warning: Color(0xFFFFB84D),
    shadow: Color(0x00000000), // dark: no shadows, cards get a 1 px border instead (LimaShadow.outline)
    blobWarm: Color(0x1FFF7A6B),
    blobViolet: Color(0x269B5CFF),
  );

  @override
  LimaPalette copyWith() => this;

  @override
  LimaPalette lerp(ThemeExtension<LimaPalette>? other, double t) => t < 0.5 ? this : (other as LimaPalette? ?? this);
}

/// Activity colours (time blocks, charts). `bar` = strong stripe, `bg` = block fill, `ink` = title, `sub` = detail.
class ActivityColors {
  const ActivityColors(this.bar, this.bg, this.ink, this.sub);
  final Color bar;
  final Color bg;
  final Color ink;
  final Color sub;
}

class LimaActivity {
  LimaActivity._();
  static const _light = <String, ActivityColors>{
    'WORK': ActivityColors(Color(0xFF2F6FE4), Color(0xFFE8F0FF), Color(0xFF1E4FB0), Color(0xFF3D5A99)),
    'STUDY': ActivityColors(Color(0xFF6D43F0), Color(0xFFEFEAFF), Color(0xFF4F2BC9), Color(0xFF5B45A8)),
    'MEAL': ActivityColors(Color(0xFFE08A00), Color(0xFFFFF1D9), Color(0xFF8A5300), Color(0xFF8A6A3A)),
    'SPORT': ActivityColors(Color(0xFF1F9D55), Color(0xFFE3F6EA), Color(0xFF146B3A), Color(0xFF3C7A55)),
    'REST': ActivityColors(Color(0xFFE5466E), Color(0xFFFFE8EF), Color(0xFFA32A4B), Color(0xFF9A4A60)),
    'COMMUTE': ActivityColors(Color(0xFF64748B), Color(0xFFEEF1F5), Color(0xFF3F4A5C), Color(0xFF5A6578)),
    'SLEEP': ActivityColors(Color(0xFF4B45D6), Color(0xFFE7E8FF), Color(0xFF322DA3), Color(0xFF4A47A0)),
  };
  static const _dark = <String, ActivityColors>{
    'WORK': ActivityColors(Color(0xFF6E9BFF), Color(0xFF1A2747), Color(0xFFCFDDFF), Color(0xFFA3B6E6)),
    'STUDY': ActivityColors(Color(0xFFA68BFF), Color(0xFF2A2150), Color(0xFFE2D8FF), Color(0xFFC3B6EE)),
    'MEAL': ActivityColors(Color(0xFFFFB84D), Color(0xFF3A2A12), Color(0xFFFFE2B0), Color(0xFFD9BC8A)),
    'SPORT': ActivityColors(Color(0xFF3DD68C), Color(0xFF173322), Color(0xFF9FF0C4), Color(0xFF8BC9A6)),
    'REST': ActivityColors(Color(0xFFFF8299), Color(0xFF3A1B27), Color(0xFFFFC7D3), Color(0xFFD99AAA)),
    'COMMUTE': ActivityColors(Color(0xFF9AA7BD), Color(0xFF232836), Color(0xFFDCE2EC), Color(0xFFAEB7C6)),
    'SLEEP': ActivityColors(Color(0xFF8A86FF), Color(0xFF1E1F45), Color(0xFFCFCDFF), Color(0xFFA9A6E6)),
  };

  /// SOCIAL / OTHER share the brand violet / slate so every block has a colour.
  static ActivityColors of(String kind, Brightness b) {
    final m = b == Brightness.dark ? _dark : _light;
    return m[kind] ?? m[kind == 'SOCIAL' ? 'REST' : 'COMMUTE']!;
  }
}

/// "Bình minh" sunrise: logo, the one "start" action per screen, highlight cards, progress rings.
class LimaGradients {
  LimaGradients._();
  static const sunriseColors = [Color(0xFFFFC24B), Color(0xFFFF7A6B), Color(0xFFFF4FA0), Color(0xFF9B5CFF)];
  static const sunrise = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: sunriseColors,
    stops: [0, .38, .7, 1],
  );
  static const button = LinearGradient(colors: [Color(0xFFFF7A6B), Color(0xFFFF4FA0), Color(0xFF9B5CFF)], stops: [0, .55, 1]);
  static const ring = LinearGradient(colors: [Color(0xFFFF7A6B), Color(0xFF9B5CFF)]);
  static const heroDark = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFFE8902F), Color(0xFFE25A6A), Color(0xFFD83F8C), Color(0xFF7D47E0)],
    stops: [0, .4, .7, 1],
  );
  static const suggestion = LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFFFFF1E8), Color(0xFFF6ECFF)]);
}

/// Type scale (owner: moderate sizes, vivid through colour). Be Vietnam Pro.
class LimaType {
  LimaType._();
  static const family = 'Be Vietnam Pro';
  static const rootTitle = 22.0;
  static const subTitle = 18.0;
  static const section = 16.0;
  static const cardTitle = 15.0;
  static const cardTitleSmall = 14.0;
  static const body = 14.0;
  static const caption = 12.0;
  static const label = 11.0;
  static const metric = 20.0;
}

/// 4-px grid.
class LimaSpace {
  LimaSpace._();
  static const xs = 4.0;
  static const s = 8.0;
  static const m = 12.0;
  static const l = 16.0;
  static const xl = 24.0;
  static const xxl = 32.0;
  static const screen = 16.0; // page gutter
  static const touch = 44.0;
}

class LimaRadius {
  LimaRadius._();
  static const s = 8.0;
  static const m = 12.0;
  static const block = 16.0;
  static const input = 16.0;
  static const tile = 18.0;
  static const card = 24.0;
  static const nav = 28.0;
  static const pill = 999.0;
}

class LimaShadow {
  LimaShadow._();

  /// Cards and surface buttons: light 0 2 12 at 5 % ink; dark none (see [outline]).
  static List<BoxShadow> card(LimaPalette p) => p.shadow.a == 0 ? const [] : [BoxShadow(color: p.shadow, blurRadius: 12, offset: const Offset(0, 2))];

  /// Floating things (navigation bar, sheets): a little more lift than a card.
  static List<BoxShadow> raised(LimaPalette p) =>
      p.shadow.a == 0 ? const [] : [BoxShadow(color: p.shadow.withValues(alpha: p.shadow.a * 1.6), blurRadius: 20, offset: const Offset(0, 4))];

  /// 1 px edge of cards and surface buttons in dark mode (where shadows do not read); none in light mode.
  static Border? outline(LimaPalette p) => p.shadow.a == 0 ? Border.all(color: p.border) : null;

  static const primaryButton = [BoxShadow(color: Color(0x246D43F0), blurRadius: 12, offset: Offset(0, 4))];
  static const assistantButton = [BoxShadow(color: Color(0x29FF4FA0), blurRadius: 14, offset: Offset(0, 4))];
}

/// Time-of-day backdrop (Hôm nay): a light glow in the top [height] of the screen that fades into `bg`.
class LimaBackdropSpec {
  LimaBackdropSpec._();

  /// Fraction of the screen height the glow covers before it has fully faded.
  static const height = .35;

  /// Strength of the sky colours over `bg` at the very top (1 = the full sky).
  static const light = .45;
  static const dark = .55;
}

/// LiMa icons, two tiers (owner's decision):
/// - list and settings rows (`LimaListIcon`): 1.6 px `primary` line icon on a 40 px `primarySoft` tile (radius 12)
///   with a small sunrise-orange dot top-right, the logo's sun, placed per icon by the art kit (`LimaIcons.dot`);
/// - feature entry points (`LimaFeatureIcon`: feature grids, onboarding, empty states, Today shortcuts): colourful
///   flat illustrated icons (`LimaFeatureArt`) on a soft neutral blob.
class LimaIconSpec {
  LimaIconSpec._();

  /// Stroke width of every LiMa line icon on the 24 px grid (the art is drawn at 1.75).
  static const stroke = 1.6;
  static const strokeScale = stroke / 1.75;

  /// Sun dot: radius on the 24 px grid, colour.
  static const dotRadius = 1.7;
  static Color dotColor(Brightness b) => b == Brightness.dark ? const Color(0xFFFFA266) : const Color(0xFFFF8A4C);

  /// List icon tile.
  static const tileSize = 40.0;
  static const tileRadius = 12.0;
  static const iconSize = 22.0;

  /// Feature icon blob tint.
  static Color blob(Brightness b) => b == Brightness.dark ? const Color(0xFF2A2438) : const Color(0xFFF6EEF2);
}

class LimaMotion {
  LimaMotion._();
  static const fast = Duration(milliseconds: 150);
  static const normal = Duration(milliseconds: 220);
  static const slow = Duration(milliseconds: 300);
  static const stagger = Duration(milliseconds: 40);
  static const curve = Curves.easeOutCubic;
  static const toast = Duration(seconds: 6);
}

extension LimaContext on BuildContext {
  LimaPalette get lima => Theme.of(this).extension<LimaPalette>() ?? (Theme.of(this).brightness == Brightness.dark ? LimaPalette.dark : LimaPalette.light);
  Brightness get brightness => Theme.of(this).brightness;
}
