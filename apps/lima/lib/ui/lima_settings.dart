import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../app/theme/lima_tokens.dart';
import 'lima_basics.dart';
import 'lima_page.dart';

/// Settings section: small label, then one card holding the rows with thin dividers (same grouping as MoMa).
class LimaSettingsGroup extends StatelessWidget {
  const LimaSettingsGroup({super.key, required this.label, required this.children});
  final String label;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(LimaSpace.xs, LimaSpace.l, 0, LimaSpace.s),
        child: Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.muted)),
      ),
      Container(
        decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(LimaRadius.card), border: LimaShadow.outline(p), boxShadow: LimaShadow.card(p)),
        clipBehavior: Clip.antiAlias,
        child: Material(
          type: MaterialType.transparency,
          child: Column(children: [
            for (final (i, c) in children.indexed) ...[
              c,
              if (i < children.length - 1) Divider(height: 1, indent: LimaSpace.l + LimaIconSpec.tileSize + LimaSpace.m, color: p.border),
            ],
          ]),
        ),
      ),
    ]);
  }
}

/// One settings row: icon tile, title, one-line subtitle (facts on separate lines), chevron or a trailing control.
class LimaSettingsItem extends StatelessWidget {
  const LimaSettingsItem({super.key, required this.icon, required this.title, this.subtitle, this.onTap, this.trailing, this.danger = false});
  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;
  final Widget? trailing;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: LimaSpace.l, vertical: LimaSpace.m),
        child: Row(children: [
          LimaListIcon(icon: icon),
          const SizedBox(width: LimaSpace.m),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: TextStyle(fontSize: LimaType.cardTitleSmall, fontWeight: FontWeight.w700, color: danger ? p.danger : p.ink)),
              if (subtitle != null && subtitle!.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(subtitle!, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
              ],
            ]),
          ),
          const SizedBox(width: LimaSpace.s),
          trailing ?? (onTap == null ? const SizedBox.shrink() : Icon(Symbols.chevron_right_rounded, color: p.muted)),
        ]),
      ),
    );
  }
}

/// A settings row with LiMa's own toggle.
class LimaSettingsToggle extends StatelessWidget {
  const LimaSettingsToggle({super.key, required this.icon, required this.title, this.subtitle, required this.value, required this.onChanged});
  final IconData icon;
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;
  @override
  Widget build(BuildContext context) => LimaSettingsItem(
        icon: icon,
        title: title,
        subtitle: subtitle,
        onTap: onChanged == null ? null : () => onChanged!(!value),
        trailing: LimaToggle(value: value, onChanged: onChanged, semantics: title),
      );
}
