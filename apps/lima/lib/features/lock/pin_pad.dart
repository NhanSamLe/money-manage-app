import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import 'pin_hasher.dart';

/// Six dots + message + numeric keypad. Calls [onCompleted] when six digits are in; a non-null result is an error:
/// the dots shake, the entry clears and the message is shown under the dots.
class PinEntry extends StatefulWidget {
  const PinEntry({super.key, required this.onCompleted, this.enabled = true, this.message, this.extraKey, this.onBrand = false});

  final Future<String?> Function(String pin) onCompleted;

  /// False while waiting out a cooldown.
  final bool enabled;

  /// Shown under the dots instead of the last error (a countdown).
  final String? message;

  /// Bottom-left key (biometric button); empty when null.
  final Widget? extraKey;

  /// White on the sunrise gradient (lock screen).
  final bool onBrand;

  @override
  State<PinEntry> createState() => PinEntryState();
}

class PinEntryState extends State<PinEntry> with SingleTickerProviderStateMixin {
  String _pin = '';
  String? _error;
  bool _busy = false;
  late final AnimationController _shake = AnimationController(vsync: this, duration: const Duration(milliseconds: 300));

  @override
  void dispose() {
    _shake.dispose();
    super.dispose();
  }

  void reset() => setState(() {
        _pin = '';
        _error = null;
      });

  Future<void> _digit(String d) async {
    if (!widget.enabled || _busy || _pin.length >= pinLength) return;
    setState(() {
      _pin += d;
      _error = null;
    });
    if (_pin.length < pinLength) return;
    setState(() => _busy = true);
    final err = await widget.onCompleted(_pin);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _pin = '';
      _error = err;
    });
    if (err != null) {
      HapticFeedback.mediumImpact();
      _shake.forward(from: 0);
    }
  }

  void _delete() {
    if (_busy || _pin.isEmpty) return;
    setState(() => _pin = _pin.substring(0, _pin.length - 1));
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final ink = widget.onBrand ? Colors.white : p.ink;
    final idle = widget.onBrand ? Colors.white.withValues(alpha: .4) : p.border;
    final fill = widget.onBrand ? Colors.white : p.primary;
    final errColor = widget.onBrand ? Colors.white : p.danger;
    final msg = widget.message ?? _error;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      AnimatedBuilder(
        animation: _shake,
        builder: (context, child) {
          final t = _shake.value;
          return Transform.translate(offset: Offset(math.sin(t * math.pi * 5) * 12 * (1 - t), 0), child: child);
        },
        child: Row(key: const ValueKey('pin-dots'), mainAxisSize: MainAxisSize.min, children: [
          for (var i = 0; i < pinLength; i++)
            AnimatedContainer(
              duration: LimaMotion.fast,
              margin: const EdgeInsets.symmetric(horizontal: LimaSpace.s),
              width: 16,
              height: 16,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: i < _pin.length ? fill : Colors.transparent,
                border: Border.all(color: i < _pin.length ? fill : idle, width: 2),
              ),
            ),
        ]),
      ),
      SizedBox(
        height: 48,
        child: Center(
          child: msg == null
              ? null
              : Text(msg,
                  key: const ValueKey('pin-message'),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: widget.message != null ? ink : errColor, fontSize: LimaType.body, fontWeight: FontWeight.w600)),
        ),
      ),
      _Keypad(ink: ink, enabled: widget.enabled && !_busy, onBrand: widget.onBrand, onDigit: _digit, onDelete: _delete, extraKey: widget.extraKey),
    ]);
  }
}

class _Keypad extends StatelessWidget {
  const _Keypad({required this.ink, required this.enabled, required this.onBrand, required this.onDigit, required this.onDelete, this.extraKey});
  final Color ink;
  final bool enabled;
  final bool onBrand;
  final ValueChanged<String> onDigit;
  final VoidCallback onDelete;
  final Widget? extraKey;

  Widget _key(String d) => PinKey(
        key: ValueKey('pin-key-$d'),
        onBrand: onBrand,
        onTap: enabled ? () => onDigit(d) : null,
        child: Text(d, style: TextStyle(fontSize: 26, fontWeight: FontWeight.w600, color: enabled ? ink : ink.withValues(alpha: .35))),
      );

  @override
  Widget build(BuildContext context) {
    Widget row(List<Widget> c) => Padding(padding: const EdgeInsets.symmetric(vertical: LimaSpace.xs + 2), child: Row(mainAxisAlignment: MainAxisAlignment.center, children: c));
    return Column(mainAxisSize: MainAxisSize.min, children: [
      row([for (final d in ['1', '2', '3']) _key(d)]),
      row([for (final d in ['4', '5', '6']) _key(d)]),
      row([for (final d in ['7', '8', '9']) _key(d)]),
      row([
        extraKey ?? const SizedBox(width: PinKey.size + LimaSpace.xl),
        _key('0'),
        PinKey(
          key: const ValueKey('pin-key-del'),
          onBrand: onBrand,
          filled: false,
          onTap: onDelete,
          semanticLabel: 'Xóa',
          child: Icon(Symbols.backspace_rounded, color: ink, size: 26),
        ),
      ]),
    ]);
  }
}

/// One round keypad button.
class PinKey extends StatelessWidget {
  const PinKey({super.key, required this.child, required this.onTap, this.onBrand = false, this.filled = true, this.semanticLabel});
  static const size = 72.0;
  final Widget child;
  final VoidCallback? onTap;
  final bool onBrand;
  final bool filled;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final bg = !filled ? Colors.transparent : (onBrand ? Colors.white.withValues(alpha: .16) : p.surface);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: LimaSpace.m),
      child: Semantics(
        button: true,
        label: semanticLabel,
        child: Material(
          color: bg,
          shape: const CircleBorder(),
          elevation: 0,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap == null
                ? null
                : () {
                    HapticFeedback.selectionClick();
                    onTap!();
                  },
            child: SizedBox(width: size, height: size, child: Center(child: child)),
          ),
        ),
      ),
    );
  }
}
