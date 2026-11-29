import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/palette.dart';
import '../../core/money/money.dart';

/// "Trong đó chưa phân loại": the part of the month's spending that has no category yet (it IS counted in the
/// totals, migration 028). One tap opens "Chọn loại nhanh".
class UnclassifiedNote extends StatelessWidget {
  const UnclassifiedNote({
    super.key,
    required this.amount,
    required this.count,
    this.hidden = false,
    this.mask = '********',
  });

  final int amount;
  final int count;
  final bool hidden;
  final String mask;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return Material(
      color: pal.warnBg,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => context.push('/classify'),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
          child: Row(
            children: [
              Icon(Symbols.help_rounded, color: pal.warnInk, size: 22),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Trong đó chưa phân loại',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: pal.warnInk,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      hidden ? mask : formatVnd(amount),
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: pal.ink,
                      ),
                    ),
                    Text(
                      '$count khoản',
                      style: TextStyle(fontSize: 12, color: pal.muted),
                    ),
                  ],
                ),
              ),
              Text(
                'Chọn loại',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: pal.accentInk,
                ),
              ),
              Icon(Symbols.chevron_right_rounded, color: pal.accentInk),
            ],
          ),
        ),
      ),
    );
  }
}
