import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../app/theme/lima_tokens.dart';

/// Text field: label ABOVE the field (meaning), placeholder "Nhập ..." inside (never an example value),
/// inline Vietnamese error under the field.
class LimaTextField extends StatelessWidget {
  const LimaTextField({
    super.key,
    required this.label,
    required this.placeholder,
    this.controller,
    this.error,
    this.onChanged,
    this.keyboard,
    this.obscure = false,
    this.maxLines = 1,
    this.formatters,
    this.info,
    this.autofocus = false,
    this.suffix,
    this.enabled = true,
    this.action,
    this.onSubmitted,
    this.autofill,
  }) : assert(placeholder == '' || placeholder.length > 0);
  final String label;
  final String placeholder;
  final TextEditingController? controller;
  final String? error;
  final ValueChanged<String>? onChanged;
  final TextInputType? keyboard;
  final bool obscure;
  final int maxLines;
  final List<TextInputFormatter>? formatters;
  final String? info;
  final bool autofocus;
  final Widget? suffix;
  final bool enabled;
  final TextInputAction? action;
  final ValueChanged<String>? onSubmitted;
  final Iterable<String>? autofill;

  /// Placeholder wording rule: "Nhập ..." for typing.
  static String nhap(String what) => 'Nhập $what';

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final border = OutlineInputBorder(borderRadius: BorderRadius.circular(LimaRadius.input), borderSide: BorderSide(color: p.border, width: 1.5));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        // Flexible: long labels / large font scale wrap instead of overflowing next to the info icon.
        Flexible(child: Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.ink))),
        if (info != null) ...[
          const SizedBox(width: 6),
          Tooltip(message: info!, triggerMode: TooltipTriggerMode.tap, child: Icon(Symbols.info_rounded, size: 16, color: p.muted)),
        ],
      ]),
      const SizedBox(height: LimaSpace.s),
      TextField(
        controller: controller,
        onChanged: onChanged,
        keyboardType: keyboard,
        obscureText: obscure,
        maxLines: obscure ? 1 : maxLines,
        inputFormatters: formatters,
        autofocus: autofocus,
        enabled: enabled,
        textInputAction: action,
        onSubmitted: onSubmitted,
        autofillHints: autofill,
        style: TextStyle(fontSize: LimaType.body, color: p.ink),
        decoration: InputDecoration(
          hintText: placeholder,
          hintStyle: TextStyle(color: p.muted, fontSize: LimaType.body),
          filled: true,
          fillColor: p.surface,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: LimaSpace.l, vertical: 14),
          enabledBorder: border,
          focusedBorder: border.copyWith(borderSide: BorderSide(color: p.primary, width: 2)),
          errorBorder: border.copyWith(borderSide: BorderSide(color: p.danger, width: 1.5)),
          focusedErrorBorder: border.copyWith(borderSide: BorderSide(color: p.danger, width: 2)),
          disabledBorder: border,
          suffixIcon: suffix,
          errorText: error,
          errorStyle: TextStyle(color: p.danger, fontSize: LimaType.caption),
          errorMaxLines: 3,
        ),
      ),
    ]);
  }
}

/// Picker field: label above, placeholder "Chọn ...", opens a [LimaSheet]-style list.
class LimaSelect<T> extends StatelessWidget {
  const LimaSelect({super.key, required this.label, required this.placeholder, required this.options, required this.value, required this.onChanged, this.error});
  final String label;
  final String placeholder;
  final Map<T, String> options;
  final T? value;
  final ValueChanged<T> onChanged;
  final String? error;

  static String chon(String what) => 'Chọn $what';

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final text = value == null ? placeholder : (options[value] ?? placeholder);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.ink)),
      const SizedBox(height: LimaSpace.s),
      InkWell(
        borderRadius: BorderRadius.circular(LimaRadius.input),
        onTap: () async {
          final picked = await showModalBottomSheet<T>(
            context: context,
            backgroundColor: p.surface,
            shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(LimaRadius.card))),
            builder: (c) => SafeArea(
              child: ListView(shrinkWrap: true, padding: const EdgeInsets.all(LimaSpace.l), children: [
                Text(label, style: TextStyle(fontSize: LimaType.section, fontWeight: FontWeight.w800, color: p.ink)),
                const SizedBox(height: LimaSpace.m),
                for (final e in options.entries)
                  ListTile(
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(LimaRadius.m)),
                    title: Text(e.value, style: TextStyle(color: p.ink, fontSize: LimaType.body)),
                    trailing: e.key == value ? Icon(Symbols.check_rounded, color: p.primary) : null,
                    onTap: () => Navigator.pop(c, e.key),
                  ),
              ]),
            ),
          );
          if (picked != null) onChanged(picked);
        },
        child: Container(
          height: 48,
          padding: const EdgeInsets.symmetric(horizontal: LimaSpace.l),
          decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(LimaRadius.input), border: Border.all(color: error != null ? p.danger : p.border, width: 1.5)),
          child: Row(children: [
            Expanded(child: Text(text, maxLines: 1, style: TextStyle(fontSize: LimaType.body, color: value == null ? p.muted : p.ink))),
            Icon(Symbols.expand_more_rounded, color: p.muted),
          ]),
        ),
      ),
      if (error != null) ...[const SizedBox(height: 6), Text(error!, style: TextStyle(color: p.danger, fontSize: LimaType.caption))],
    ]);
  }
}
