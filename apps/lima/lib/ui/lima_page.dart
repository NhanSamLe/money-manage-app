import 'package:material_ui/material_ui.dart';

import '../app/theme/lima_tokens.dart';
import 'art/art.dart';
import 'lima_basics.dart';

/// Standard sub page: header with back, scrolling body on the 4-px grid.
class LimaSubPage extends StatelessWidget {
  const LimaSubPage({super.key, required this.title, required this.children, this.subtitle, this.actionIcon, this.actionLabel, this.action, this.headerArt});
  final String title;

  /// Optional header art behind the top of the page (Cài đặt).
  final LimaHeaderKind? headerArt;
  final String? subtitle;
  final List<Widget> children;
  final IconData? actionIcon;
  final String? actionLabel;
  final VoidCallback? action;

  Widget _withArt(Widget child) => headerArt == null ? child : LimaHeaderArea(art: headerArt!, child: child);

  @override
  Widget build(BuildContext context) => Scaffold(
        body: LimaBackground(
          child: SafeArea(
            child: _withArt(Column(children: [
              LimaHeader(title: title, subtitle: subtitle, actionIcon: actionIcon, actionLabel: actionLabel, action: action),
              Expanded(child: ListView(padding: const EdgeInsets.fromLTRB(LimaSpace.screen, LimaSpace.s, LimaSpace.screen, 40), children: children)),
            ])),
          ),
        ),
      );
}

/// Custom on/off pill (no stock Switch).
class LimaToggle extends StatelessWidget {
  const LimaToggle({super.key, required this.value, required this.onChanged, required this.semantics});
  final bool value;
  final ValueChanged<bool>? onChanged;
  final String semantics;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Semantics(
      toggled: value,
      label: semantics,
      button: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onChanged == null ? null : () => onChanged!(!value),
        child: AnimatedContainer(
          duration: LimaMotion.fast,
          width: 48,
          height: 28,
          padding: const EdgeInsets.all(LimaSpace.xs - 1),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            gradient: value ? const LinearGradient(colors: LimaGradients.sunriseColors) : null,
            color: value ? null : p.surface2,
            border: Border.all(color: value ? Colors.transparent : p.border),
          ),
          alignment: value ? Alignment.centerRight : Alignment.centerLeft,
          child: Container(width: 22, height: 22, decoration: const BoxDecoration(shape: BoxShape.circle, color: Colors.white)),
        ),
      ),
    );
  }
}

/// Title + detail (one fact per line) + toggle, inside a card.
class LimaToggleRow extends StatelessWidget {
  const LimaToggleRow({super.key, required this.title, this.detail, required this.value, required this.onChanged, this.icon});
  final String title;
  final String? detail;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return LimaCard(
      // The whole row switches, not only the small switch.
      onTap: onChanged == null ? null : () => onChanged!(!value),
      child: Row(children: [
        if (icon != null) ...[LimaIconTile(icon: icon!, size: 36), const SizedBox(width: LimaSpace.m)],
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: TextStyle(fontSize: LimaType.cardTitle, fontWeight: FontWeight.w700, color: p.ink)),
            if (detail != null) ...[
              const SizedBox(height: LimaSpace.xs),
              Text(detail!, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
            ],
          ]),
        ),
        const SizedBox(width: LimaSpace.m),
        LimaToggle(value: value, onChanged: onChanged, semantics: title),
      ]),
    );
  }
}

/// Numbered steps for a guided permission screen.
class LimaSteps extends StatelessWidget {
  const LimaSteps({super.key, required this.steps});
  final List<String> steps;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Column(children: [
      for (final (i, s) in steps.indexed)
        Padding(
          padding: const EdgeInsets.only(bottom: LimaSpace.s),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              width: 24,
              height: 24,
              alignment: Alignment.center,
              decoration: BoxDecoration(shape: BoxShape.circle, color: p.primarySoft),
              child: Text('${i + 1}', style: TextStyle(fontSize: LimaType.caption, fontWeight: FontWeight.w800, color: p.primaryInk)),
            ),
            const SizedBox(width: LimaSpace.m),
            Expanded(child: Padding(padding: const EdgeInsets.only(top: 2), child: Text(s, style: TextStyle(fontSize: LimaType.body, color: p.ink)))),
          ]),
        ),
    ]);
  }
}
