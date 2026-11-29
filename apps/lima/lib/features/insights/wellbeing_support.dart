import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/theme/lima_tokens.dart';
import '../../ui/lima_basics.dart';
import 'insights_logic.dart';

/// Opens the phone dialer (the owner presses call; LiMa never calls by itself). Overridable in tests.
Future<void> Function(Uri) dialNumber = (uri) async {
  await launchUrl(uri, mode: LaunchMode.externalApplication);
};

/// Support card: intro, then one tappable line per help line (115 first, Ngày Mai with its hours on its own line).
class SupportCard extends StatelessWidget {
  const SupportCard({super.key, required this.level});
  final Distress level;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    Widget line(IconData icon, String label, String? sub, Uri tel) => InkWell(
          key: ValueKey('support-${tel.path}'),
          borderRadius: BorderRadius.circular(LimaRadius.m),
          onTap: () => dialNumber(tel),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: LimaSpace.s),
            child: Row(children: [
              LimaIconTile(icon: icon, size: 36),
              const SizedBox(width: LimaSpace.m),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(label, style: TextStyle(fontSize: LimaType.body, fontWeight: FontWeight.w700, color: p.primaryInk)),
                  if (sub != null) Text(sub, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                ]),
              ),
              Icon(Symbols.call_rounded, color: p.primary, semanticLabel: 'Gọi'),
            ]),
          ),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      Text(level == Distress.severe ? supportSevere : supportConcern, textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.body, color: p.muted, height: 1.45)),
      const SizedBox(height: LimaSpace.m),
      line(Symbols.emergency_rounded, supportEmergency, null, Uri(scheme: 'tel', path: supportEmergencyTel)),
      line(Symbols.support_agent_rounded, supportHotline, supportHotlineHours, Uri(scheme: 'tel', path: supportHotlineTel)),
    ]);
  }
}

/// Gentle dialog (icon circle, full-width button) when text the owner wrote shows distress. Checked on the device,
/// never sent anywhere, never a diagnosis.
Future<void> showWellbeingSupport(BuildContext context, String text) async {
  final level = distressLevel(text);
  if (level == Distress.none || !context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (c) {
      final p = c.lima;
      final color = level == Distress.severe ? p.warning : p.primary;
      return Dialog(
        backgroundColor: p.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(LimaRadius.card)),
        insetPadding: const EdgeInsets.symmetric(horizontal: LimaSpace.xl),
        child: Padding(
          padding: const EdgeInsets.all(LimaSpace.xl),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Center(
              child: Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(color: color.withValues(alpha: .14), shape: BoxShape.circle),
                child: Icon(Symbols.volunteer_activism_rounded, color: color, size: 28),
              ),
            ),
            const SizedBox(height: LimaSpace.l),
            Text(supportTitle, textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.subTitle, fontWeight: FontWeight.w800, color: p.ink)),
            const SizedBox(height: LimaSpace.s),
            SupportCard(level: level),
            const SizedBox(height: LimaSpace.l),
            LimaButton(label: 'Cảm ơn LiMa', height: 48, onPressed: () => Navigator.pop(c)),
          ]),
        ),
      );
    },
  );
}
