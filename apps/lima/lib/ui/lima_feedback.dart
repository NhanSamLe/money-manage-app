import 'dart:async';

import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../app/theme/lima_tokens.dart';
import 'lima_basics.dart';

enum LimaTone { info, success, warning, danger }

/// The one dialog pattern: icon circle, centred title + short message, then a FULL-WIDTH action row: two buttons
/// share the width equally (Expanded), labels one line; a single action is full width too.
class LimaDialog extends StatelessWidget {
  const LimaDialog({super.key, required this.title, this.message, required this.primary, this.secondary, this.tone = LimaTone.info, this.icon});
  final String title;
  final String? message;
  final String primary;
  final String? secondary;
  final LimaTone tone;
  final IconData? icon;

  static Future<bool> show(BuildContext context, {required String title, String? message, required String primary, String? secondary, LimaTone tone = LimaTone.info, IconData? icon}) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (_) => LimaDialog(title: title, message: message, primary: primary, secondary: secondary, tone: tone, icon: icon),
    );
    return r ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final (Color c, IconData i) = switch (tone) {
      LimaTone.danger => (p.danger, Symbols.delete_rounded),
      LimaTone.success => (p.success, Symbols.check_rounded),
      LimaTone.warning => (p.warning, Symbols.warning_rounded),
      LimaTone.info => (p.primary, Symbols.info_rounded),
    };
    return Dialog(
      backgroundColor: p.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(LimaRadius.card)),
      insetPadding: const EdgeInsets.symmetric(horizontal: LimaSpace.xl),
      child: Padding(
        padding: const EdgeInsets.all(LimaSpace.xl),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            key: const ValueKey('lima-dialog-icon'),
            width: 56,
            height: 56,
            decoration: BoxDecoration(color: c.withValues(alpha: .14), shape: BoxShape.circle),
            child: Center(child: LimaGlyph(icon ?? i, color: c, size: 28, duotone: false)),
          ),
          const SizedBox(height: LimaSpace.l),
          Text(title, textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.subTitle, fontWeight: FontWeight.w800, color: p.ink)),
          if (message != null) ...[
            const SizedBox(height: LimaSpace.s),
            Text(message!, textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.body, color: p.muted, height: 1.45)),
          ],
          const SizedBox(height: LimaSpace.xl),
          Row(key: const ValueKey('lima-dialog-actions'), children: [
            if (secondary != null) ...[
              Expanded(child: LimaButton(key: const ValueKey('lima-dialog-secondary'), label: secondary!, kind: LimaButtonKind.outline, height: 48, onPressed: () => Navigator.pop(context, false))),
              const SizedBox(width: LimaSpace.m),
            ],
            Expanded(
              child: LimaButton(
                key: const ValueKey('lima-dialog-primary'),
                label: primary,
                height: 48,
                kind: tone == LimaTone.danger ? LimaButtonKind.danger : LimaButtonKind.primary,
                onPressed: () => Navigator.pop(context, true),
              ),
            ),
          ]),
        ]),
      ),
    );
  }
}

/// Bottom sheet with a title row and optional Đặt lại / Áp dụng (n) footer (filter sheets).
Future<T?> showLimaSheet<T>(BuildContext context, {required String title, required Widget child, String? apply, VoidCallback? onReset, T Function()? onApply}) {
  final p = context.lima;
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    backgroundColor: p.surface,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(LimaRadius.card))),
    builder: (c) => SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(LimaSpace.screen, LimaSpace.m, LimaSpace.screen, LimaSpace.l + MediaQuery.of(c).viewInsets.bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: p.border, borderRadius: BorderRadius.circular(2)))),
          const SizedBox(height: LimaSpace.m),
          Text(title, style: TextStyle(fontSize: LimaType.subTitle, fontWeight: FontWeight.w800, color: p.ink)),
          const SizedBox(height: LimaSpace.l),
          Flexible(child: SingleChildScrollView(child: child)),
          if (apply != null) ...[
            const SizedBox(height: LimaSpace.l),
            Row(children: [
              Expanded(child: LimaButton(label: 'Đặt lại', kind: LimaButtonKind.outline, height: 48, onPressed: onReset)),
              const SizedBox(width: LimaSpace.m),
              Expanded(child: LimaButton(label: apply, height: 48, onPressed: () => Navigator.pop(c, onApply?.call()))),
            ]),
          ],
        ]),
      ),
    ),
  );
}

/// Toast with optional Hoàn tác (6 s), shown above the bottom navigation.
class LimaToast {
  LimaToast._();
  static void show(BuildContext context, String message, {VoidCallback? undo, LimaTone tone = LimaTone.success}) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    final p = context.lima;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      duration: LimaMotion.toast,
      behavior: SnackBarBehavior.floating,
      backgroundColor: const Color(0xFF262040),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      content: Row(children: [
        Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(color: switch (tone) { LimaTone.danger => p.danger, LimaTone.info => p.primary, _ => const Color(0xFF1F9D55) }, shape: BoxShape.circle),
          child: Icon(switch (tone) { LimaTone.danger => Symbols.close_rounded, LimaTone.info => Symbols.sync_rounded, _ => Symbols.check_rounded }, size: 16, color: Colors.white),
        ),
        const SizedBox(width: LimaSpace.m),
        Expanded(child: Text(message, style: const TextStyle(color: Color(0xFFF4F1FF), fontSize: 13, fontWeight: FontWeight.w600))),
      ]),
      action: undo == null ? null : SnackBarAction(label: 'Hoàn tác', textColor: const Color(0xFFC9B8FF), onPressed: undo),
    ));
  }
}

/// Debouncer for search fields.
class Debounce {
  Debounce(this.delay);
  final Duration delay;
  Timer? _t;
  void call(void Function() f) {
    _t?.cancel();
    _t = Timer(delay, f);
  }

  void dispose() => _t?.cancel();
}
