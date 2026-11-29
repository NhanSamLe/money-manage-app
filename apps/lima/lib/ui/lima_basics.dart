import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../app/theme/lima_tokens.dart';
import 'art/art.dart';
import 'art/art_model.dart';

/// Button variants of the design: primary (solid violet), sunrise (the one "start" action per screen),
/// soft (violet tint), outline. Pill shaped, never wrapping (one-line label, scaled down if needed).
enum LimaButtonKind { primary, sunrise, soft, outline, danger }

class LimaButton extends StatelessWidget {
  const LimaButton({super.key, required this.label, this.onPressed, this.kind = LimaButtonKind.primary, this.icon, this.height = 52, this.busy = false});
  final String label;
  final VoidCallback? onPressed;
  final LimaButtonKind kind;
  final IconData? icon;
  final double height;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final enabled = onPressed != null && !busy;
    final (Color? bg, Gradient? grad, Color fg, Border? border, List<BoxShadow>? shadow) = switch (kind) {
      LimaButtonKind.primary => (p.primary, null, Colors.white, null, enabled ? LimaShadow.primaryButton : null),
      LimaButtonKind.sunrise => (null, LimaGradients.button, Colors.white, null, null),
      LimaButtonKind.soft => (p.primarySoft, null, p.primaryInk, null, null),
      LimaButtonKind.outline => (p.surface, null, p.ink, Border.all(color: p.border, width: 1.5), null),
      LimaButtonKind.danger => (p.danger, null, Colors.white, null, null),
    };
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: AnimatedOpacity(
        duration: LimaMotion.fast,
        opacity: enabled ? 1 : 0.45,
        child: Container(
          height: height,
          decoration: BoxDecoration(color: bg, gradient: grad, border: border, borderRadius: BorderRadius.circular(LimaRadius.pill), boxShadow: shadow),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(LimaRadius.pill),
              onTap: enabled ? onPressed : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: LimaSpace.l),
                child: Center(
                  child: busy
                      ? SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2, color: fg))
                      : FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            if (icon != null) ...[LimaGlyph(icon!, size: 18, color: fg, duotone: false), const SizedBox(width: LimaSpace.s)],
                            Text(label, maxLines: 1, softWrap: false, style: TextStyle(color: fg, fontSize: height >= 52 ? 15 : 14, fontWeight: FontWeight.w700)),
                          ]),
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Material Symbols that have a LiMa icon with the same meaning: shared components draw the LiMa icon instead.
final limaIconFor = <IconData, LimaIcons>{
  Symbols.wb_sunny_rounded: LimaIcons.sun,
  Symbols.today_rounded: LimaIcons.today,
  Symbols.calendar_month_rounded: LimaIcons.calendar,
  Symbols.task_alt_rounded: LimaIcons.task,
  Symbols.checklist_rounded: LimaIcons.task,
  Symbols.bar_chart_rounded: LimaIcons.review,
  Symbols.insights_rounded: LimaIcons.review,
  Symbols.timer_rounded: LimaIcons.focus,
  Symbols.bedtime_rounded: LimaIcons.sleep,
  Symbols.favorite_rounded: LimaIcons.heart,
  Symbols.health_and_safety_rounded: LimaIcons.health,
  Symbols.restaurant_rounded: LimaIcons.restaurant,
  Symbols.directions_bus_rounded: LimaIcons.commute,
  Symbols.work_rounded: LimaIcons.work,
  Symbols.school_rounded: LimaIcons.study,
  Symbols.directions_run_rounded: LimaIcons.sport,
  Symbols.self_improvement_rounded: LimaIcons.rest,
  Symbols.groups_rounded: LimaIcons.social,
  Symbols.menu_book_rounded: LimaIcons.journal,
  Symbols.pin_drop_rounded: LimaIcons.place,
  Symbols.location_on_rounded: LimaIcons.place,
  Symbols.where_to_vote_rounded: LimaIcons.checkin,
  Symbols.encrypted_rounded: LimaIcons.vault,
  Symbols.key_rounded: LimaIcons.vault,
  Symbols.pin_rounded: LimaIcons.pin,
  Symbols.password_rounded: LimaIcons.pin,
  Symbols.fingerprint_rounded: LimaIcons.fingerprint,
  Symbols.verified_user_rounded: LimaIcons.shield,
  Symbols.devices_rounded: LimaIcons.device,
  Symbols.phone_android_rounded: LimaIcons.device,
  Symbols.smartphone_rounded: LimaIcons.device,
  Symbols.notifications_rounded: LimaIcons.bell,
  Symbols.settings_rounded: LimaIcons.settings,
  Symbols.person_rounded: LimaIcons.profile,
  Symbols.sync_rounded: LimaIcons.sync,
  Symbols.system_update_rounded: LimaIcons.sync,
  Symbols.cloud_off_rounded: LimaIcons.offline,
  Symbols.rainy_rounded: LimaIcons.rain,
  Symbols.partly_cloudy_day_rounded: LimaIcons.cloud,
  Symbols.auto_awesome_rounded: LimaIcons.sparkle,
  Symbols.mic_rounded: LimaIcons.mic,
  Symbols.add_rounded: LimaIcons.add,
  Symbols.arrow_back_rounded: LimaIcons.back,
  Symbols.close_rounded: LimaIcons.close,
  Symbols.more_horiz_rounded: LimaIcons.more,
  Symbols.mood_rounded: LimaIcons.energy,
  Symbols.event_repeat_rounded: LimaIcons.habits,
  Symbols.local_fire_department_rounded: LimaIcons.streak,
  Symbols.schedule_rounded: LimaIcons.clock,
  Symbols.alarm_rounded: LimaIcons.clock,
  Symbols.hub_rounded: LimaIcons.link,
  Symbols.link_rounded: LimaIcons.link,
  Symbols.dark_mode_rounded: LimaIcons.lunar,
  Symbols.nightlight_rounded: LimaIcons.lunar,
  Symbols.widgets_rounded: LimaIcons.widgets,
  Symbols.cloud_download_rounded: LimaIcons.download,
  Symbols.brightness_6_rounded: LimaIcons.theme,
  Symbols.flag_rounded: LimaIcons.flag,
  Symbols.info_rounded: LimaIcons.info,
  Symbols.lightbulb_rounded: LimaIcons.idea,
  Symbols.psychology_rounded: LimaIcons.idea,
  Symbols.event_rounded: LimaIcons.calendar,
  Symbols.map_rounded: LimaIcons.map,
  Symbols.photo_library_rounded: LimaIcons.moment,
  Symbols.timeline_rounded: LimaIcons.timeline,
  Symbols.footprint_rounded: LimaIcons.steps,
  Symbols.directions_walk_rounded: LimaIcons.steps,
  Symbols.local_cafe_rounded: LimaIcons.coffee,
};

/// [icon] as a LiMa icon when one has the same meaning ([limaIconFor]), else the Material symbol (Rounded, weight and
/// optical size tuned to the LiMa stroke). [dot] draws the sun dot.
class LimaGlyph extends StatelessWidget {
  const LimaGlyph(this.icon, {super.key, required this.size, required this.color, this.semanticLabel, this.duotone, this.dot = false, this.flatFill});
  final IconData icon;
  final double size;
  final Color color;
  final String? semanticLabel;
  final bool? duotone;
  final bool dot;
  final double? flatFill;
  @override
  Widget build(BuildContext context) {
    final l = limaIconFor[icon];
    if (l != null) return LimaIcon(l, size: size, color: color, semanticLabel: semanticLabel, duotone: duotone, dot: dot, flatFill: flatFill);
    // Material Symbols weight 400 ≈ 2 px at 24: scale to the LiMa stroke.
    final weight = (LimaIconSpec.stroke / 2 * 400).clamp(200, 600).roundToDouble();
    final glyph = Icon(icon, size: size, color: color, semanticLabel: semanticLabel, weight: weight, opticalSize: size.clamp(20, 48), grade: 0, fill: 0);
    if (!dot) return glyph;
    final k = size / 24;
    return SizedBox.square(
      dimension: size,
      child: Stack(clipBehavior: Clip.none, children: [
        glyph,
        Positioned(
          left: (22.5 - LimaIconSpec.dotRadius) * k,
          top: (1.5 - LimaIconSpec.dotRadius) * k,
          child: Container(
            width: LimaIconSpec.dotRadius * 2 * k,
            height: LimaIconSpec.dotRadius * 2 * k,
            decoration: BoxDecoration(shape: BoxShape.circle, color: LimaIconSpec.dotColor(context.brightness)),
          ),
        ),
      ]),
    );
  }
}

/// Quick-choice chip. `colors` lets habit chips use the activity palette.
class LimaChip extends StatelessWidget {
  const LimaChip({super.key, required this.label, this.selected = false, this.onTap, this.icon, this.colors});
  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final IconData? icon;
  final ActivityColors? colors;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final bg = selected ? p.primary : (colors?.bg ?? p.primarySoft);
    final fg = selected ? Colors.white : (colors?.ink ?? p.primaryInk);
    return Material(
      color: bg,
      shape: StadiumBorder(side: colors != null && !selected ? BorderSide(color: colors!.bar.withValues(alpha: .25), width: 1.5) : BorderSide.none),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: LimaSpace.l),
          alignment: Alignment.center,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (icon != null) ...[LimaGlyph(icon!, size: 16, color: fg, duotone: false), const SizedBox(width: 6)],
            Text(label, maxLines: 1, style: TextStyle(color: fg, fontSize: 13, fontWeight: selected ? FontWeight.w700 : FontWeight.w600)),
          ]),
        ),
      ),
    );
  }
}

class LimaCard extends StatelessWidget {
  const LimaCard({super.key, required this.child, this.padding = const EdgeInsets.all(LimaSpace.l), this.onTap, this.gradient, this.color});
  final Widget child;
  final EdgeInsets padding;
  final VoidCallback? onTap;
  final Gradient? gradient;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Container(
      decoration: BoxDecoration(
        color: gradient == null ? (color ?? p.surface) : null,
        gradient: gradient,
        borderRadius: BorderRadius.circular(LimaRadius.card),
        border: gradient == null ? LimaShadow.outline(p) : null,
        boxShadow: gradient == null ? LimaShadow.card(p) : null,
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(borderRadius: BorderRadius.circular(LimaRadius.card), onTap: onTap, child: Padding(padding: padding, child: child)),
      ),
    );
  }
}

/// Icon of a settings / list row: 22 px `primary` line icon on a 40 px `primarySoft` tile (radius 12) with the sun
/// dot ([LimaIconSpec]). [colors] tints it with an activity colour (time blocks, no dot).
class LimaListIcon extends StatelessWidget {
  const LimaListIcon({super.key, required IconData this.icon, this.size = LimaIconSpec.tileSize, this.colors}) : art = null;

  /// A LiMa icon directly (no Material symbol lookup).
  const LimaListIcon.art(LimaIcons this.art, {super.key, this.size = LimaIconSpec.tileSize, this.colors}) : icon = null;
  final IconData? icon;
  final LimaIcons? art;
  final double size;
  final ActivityColors? colors;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final k = size / LimaIconSpec.tileSize;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: colors?.bg ?? p.primarySoft, borderRadius: BorderRadius.circular(LimaIconSpec.tileRadius * k)),
      child: art != null
          ? LimaIcon(art!, size: LimaIconSpec.iconSize * k, color: colors?.bar ?? p.primary, dot: colors == null)
          : LimaGlyph(icon!, size: LimaIconSpec.iconSize * k, color: colors?.bar ?? p.primary, dot: colors == null),
    );
  }
}

/// Icon of a feature entry point (feature grids, onboarding, empty states, Today shortcuts): a colourful flat
/// illustrated icon on a soft neutral blob.
class LimaFeatureIcon extends StatelessWidget {
  const LimaFeatureIcon(this.art, {super.key, this.size = 56, this.semanticLabel});
  final LimaFeatureArt art;
  final double size;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final r = Radius.elliptical;
    final blob = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: LimaIconSpec.blob(context.brightness),
        borderRadius: BorderRadius.only(
          topLeft: r(size * .42, size * .5),
          topRight: r(size * .58, size * .44),
          bottomRight: r(size * .55, size * .56),
          bottomLeft: r(size * .45, size * .5),
        ),
      ),
      child: SizedBox.square(dimension: size * .72, child: CustomPaint(painter: ArtPainter(art.art, const ArtStyle(ink: Color(0xFF1B1630), knock: Color(0xFFFFFFFF), sun: LimaGradients.sunrise)))),
    );
    if (semanticLabel == null) return ExcludeSemantics(child: blob);
    return Semantics(label: semanticLabel, image: true, child: ExcludeSemantics(child: blob));
  }
}

/// Kept for existing callers: a list icon ([LimaListIcon]); [sunrise] = the one brand moment of a screen (sunrise
/// gradient tile, white icon).
class LimaIconTile extends StatelessWidget {
  const LimaIconTile({super.key, required this.icon, this.size = LimaIconSpec.tileSize, this.colors, this.sunrise = false});
  final IconData icon;
  final double size;
  final ActivityColors? colors;
  final bool sunrise;

  @override
  Widget build(BuildContext context) {
    if (!sunrise) return LimaListIcon(icon: icon, size: size, colors: colors);
    final k = size / LimaIconSpec.tileSize;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(gradient: LimaGradients.sunrise, borderRadius: BorderRadius.circular(LimaIconSpec.tileRadius * k)),
      child: LimaGlyph(icon, size: LimaIconSpec.iconSize * k, color: Colors.white),
    );
  }
}

IconData activityIcon(String kind) => switch (kind) {
      'WORK' => Symbols.work_rounded,
      'STUDY' => Symbols.school_rounded,
      'MEAL' => Symbols.restaurant_rounded,
      'SPORT' => Symbols.directions_run_rounded,
      'REST' => Symbols.self_improvement_rounded,
      'COMMUTE' => Symbols.directions_bus_rounded,
      'SLEEP' => Symbols.bedtime_rounded,
      'SOCIAL' => Symbols.groups_rounded,
      _ => Symbols.event_rounded,
    };

const kindLabels = {
  'WORK': 'Làm việc',
  'STUDY': 'Học tập',
  'MEAL': 'Ăn uống',
  'SPORT': 'Vận động',
  'REST': 'Nghỉ ngơi',
  'COMMUTE': 'Di chuyển',
  'SLEEP': 'Ngủ',
  'SOCIAL': 'Gặp gỡ',
  'OTHER': 'Khác',
};

/// Header: root pages (title 22, optional small date line above, one icon action) and pushed pages (44×44 back
/// button, title 18, optional one-line subtitle). Toggles never go here: use [LimaSegmented] below the header.
class LimaHeader extends StatelessWidget {
  const LimaHeader({super.key, required this.title, this.overline, this.subtitle, this.action, this.actionIcon, this.actionLabel, this.root = false, this.extra, this.leading});
  final String title;

  /// Shown left of the title (the companion on Hôm nay and on Bơ's chat).
  final Widget? leading;

  /// A second square button left of the action (the bell on Hôm nay).
  final Widget? extra;
  final String? overline;
  final String? subtitle;
  final VoidCallback? action;
  final IconData? actionIcon;
  final String? actionLabel;
  final bool root;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Padding(
      padding: const EdgeInsets.fromLTRB(LimaSpace.screen, LimaSpace.m, LimaSpace.screen, LimaSpace.s),
      child: Row(children: [
        if (!root) ...[
          LimaSquareButton(icon: Symbols.arrow_back_rounded, label: 'Quay lại', onTap: () => Navigator.of(context).maybePop()),
          const SizedBox(width: LimaSpace.m),
        ],
        if (leading != null) ...[leading!, const SizedBox(width: LimaSpace.m)],
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            if (overline != null) Text(overline!, maxLines: 1, style: TextStyle(fontSize: LimaType.caption, color: p.muted, fontWeight: FontWeight.w600)),
            Text(title, maxLines: 1, overflow: TextOverflow.visible, softWrap: false,
                style: TextStyle(fontSize: root ? LimaType.rootTitle : LimaType.subTitle, fontWeight: FontWeight.w800, letterSpacing: -.4, color: p.ink)),
            if (subtitle != null) Text(subtitle!, maxLines: 1, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
          ]),
        ),
        if (extra != null) ...[extra!, const SizedBox(width: LimaSpace.s)],
        if (actionIcon != null) LimaSquareButton(icon: actionIcon!, label: actionLabel ?? '', onTap: action),
      ]),
    );
  }
}

class LimaSquareButton extends StatelessWidget {
  const LimaSquareButton({super.key, required this.icon, required this.label, this.onTap, this.badge});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final int? badge;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Tooltip(
      message: label,
      child: Stack(clipBehavior: Clip.none, children: [
        Container(
          width: LimaSpace.touch,
          height: LimaSpace.touch,
          decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(LimaRadius.m + 2), border: Border.all(color: p.border)),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(borderRadius: BorderRadius.circular(LimaRadius.m + 2), onTap: onTap, child: Center(child: LimaGlyph(icon, size: 22, color: p.ink, semanticLabel: label, duotone: false))),
          ),
        ),
        if ((badge ?? 0) > 0)
          Positioned(
            right: -4,
            top: -4,
            child: Container(
              constraints: const BoxConstraints(minWidth: 18),
              height: 18,
              padding: const EdgeInsets.symmetric(horizontal: 5),
              decoration: BoxDecoration(color: p.accent, borderRadius: BorderRadius.circular(9)),
              alignment: Alignment.center,
              child: Text('$badge', style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w800)),
            ),
          ),
      ]),
    );
  }
}

/// Segmented control row (Ngày / Tuần / Tháng, Kế hoạch / Thực tế).
class LimaSegmented<T> extends StatelessWidget {
  const LimaSegmented({super.key, required this.values, required this.labels, required this.selected, required this.onChanged});
  final List<T> values;
  final List<String> labels;
  final T selected;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Container(
      height: 44,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(color: p.primarySoft, borderRadius: BorderRadius.circular(LimaRadius.pill)),
      child: Row(children: [
        for (var i = 0; i < values.length; i++)
          Expanded(
            child: GestureDetector(
              onTap: () => onChanged(values[i]),
              child: AnimatedContainer(
                duration: LimaMotion.normal,
                curve: LimaMotion.curve,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: values[i] == selected ? p.surface : Colors.transparent,
                  borderRadius: BorderRadius.circular(LimaRadius.pill),
                  border: values[i] == selected ? Border.all(color: p.border) : null,
                ),
                child: Text(labels[i], maxLines: 1,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: values[i] == selected ? p.primaryInk : p.muted)),
              ),
            ),
          ),
      ]),
    );
  }
}

class LimaSectionHeader extends StatelessWidget {
  const LimaSectionHeader({super.key, required this.title, this.actionLabel, this.onAction, this.info});
  final String title;
  final String? actionLabel;
  final VoidCallback? onAction;
  final String? info;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Row(children: [
      Text(title, style: TextStyle(fontSize: LimaType.section, fontWeight: FontWeight.w800, color: p.ink)),
      if (info != null) ...[const SizedBox(width: 6), LimaInfo(message: info!)],
      const Spacer(),
      if (actionLabel != null)
        TextButton(onPressed: onAction, child: Text(actionLabel!, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.primary))),
    ]);
  }
}

/// ⓘ tooltip: explanations live here instead of paragraphs.
class LimaInfo extends StatelessWidget {
  const LimaInfo({super.key, required this.message});
  final String message;
  @override
  Widget build(BuildContext context) => Tooltip(
        message: message,
        triggerMode: TooltipTriggerMode.tap,
        child: Icon(Symbols.info_rounded, size: 16, color: context.lima.muted),
      );
}

/// Empty / error state: a LiMa illustration ([art]) or, where no illustration fits, an icon tile ([icon]).
class LimaEmpty extends StatelessWidget {
  const LimaEmpty({super.key, this.icon, this.art, required this.title, this.detail, this.action, this.actionLabel})
      : assert(icon != null || art != null, 'LimaEmpty needs an icon or an illustration');
  final IconData? icon;
  final LimaIllustrationKind? art;
  final String title;
  final String? detail;
  final VoidCallback? action;
  final String? actionLabel;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Padding(
      padding: const EdgeInsets.all(LimaSpace.xl),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        if (art != null) LimaIllustration(art!, width: 176) else LimaListIcon(icon: icon!, size: 56),
        const SizedBox(height: LimaSpace.m),
        Text(title, textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.cardTitle, fontWeight: FontWeight.w700, color: p.ink)),
        if (detail != null) ...[
          const SizedBox(height: LimaSpace.xs),
          Text(detail!, textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
        ],
        if (action != null) ...[
          const SizedBox(height: LimaSpace.l),
          LimaButton(label: actionLabel ?? 'Thử lại', onPressed: action, kind: LimaButtonKind.soft, height: 44),
        ],
      ]),
    );
  }
}

/// Ambient (looping) art motion: the Hôm nay sky and the companion's idle loop. Reduced motion always wins (the art
/// widgets read MediaQuery.disableAnimations); tests turn this off so pumpAndSettle can settle.
class LimaAmbient {
  LimaAmbient._();
  static bool enabled = true;
}

/// Header art behind the top of a page (journal...): weighted to the right, never takes taps, and faded out with a soft
/// radial mask so no edge of its box shows. Use it only on headers without action buttons (it would sit behind them).
class LimaHeaderArea extends StatelessWidget {
  const LimaHeaderArea({super.key, required this.art, required this.child, this.height = 120, this.show = true});
  final LimaHeaderKind art;
  final Widget child;
  final double height;

  /// False drops the art (e.g. while the header shows an action).
  final bool show;
  @override
  Widget build(BuildContext context) => !show
      ? child
      : Stack(children: [
          Positioned(
            top: 0,
            right: 0,
            width: height * 2.2,
            height: height,
            child: IgnorePointer(
              child: ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (r) => const RadialGradient(
                  center: Alignment(.55, -.2),
                  radius: .95,
                  colors: [Color(0xB3000000), Color(0x59000000), Color(0x00000000)],
                  stops: [0, .55, 1],
                ).createShader(r),
                child: LimaHeaderArt(art, height: height),
              ),
            ),
          ),
          child,
        ]);
}

/// Soft sunrise blobs behind pages (not a plain background).
class LimaBackground extends StatelessWidget {
  const LimaBackground({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    Widget blob(Color c, double size) => IgnorePointer(
          child: Container(width: size, height: size, decoration: BoxDecoration(shape: BoxShape.circle, gradient: RadialGradient(colors: [c, c.withValues(alpha: 0)], stops: const [0, .7]))),
        );
    return ColoredBox(
      color: p.bg,
      child: Stack(children: [
        Positioned(left: -110, top: -150, child: blob(p.blobWarm, 340)),
        Positioned(right: -140, top: -110, child: blob(p.blobViolet, 320)),
        Positioned.fill(child: child),
      ]),
    );
  }
}

/// Bottom space for scrolling content on the root tabs: the shell (extendBody) reports the floating quick-log bar,
/// the navigation bar and the system inset in MediaQuery padding; +16 so the last card scrolls fully above them.
double shellBottom(BuildContext context) => MediaQuery.paddingOf(context).bottom + LimaSpace.l;
