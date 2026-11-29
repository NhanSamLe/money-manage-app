import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../ui/art/art.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_feedback.dart';
import '../../ui/lima_page.dart';
import '../../ui/lima_schedule.dart';
import 'bo_sync.dart';

/// Cài đặt → Bơ: "Bơ nổi trên màn hình" (OFF by default) with what it does, the permission it needs and every way to
/// hide it. The native side keeps the switch (BoBubble.kt), so the tile, shortcut and drag-to-× stay in step.
class BoSettingsPage extends ConsumerStatefulWidget {
  const BoSettingsPage({super.key, this.native = const BoNative()});
  final BoNative native;
  @override
  ConsumerState<BoSettingsPage> createState() => _BoSettingsPageState();
}

class _BoSettingsPageState extends ConsumerState<BoSettingsPage> with WidgetsBindingObserver {
  bool _on = false;
  bool _permission = false;
  bool _askedPermission = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Back from "Hiển thị trên ứng dụng khác": turn on when the permission was just granted.
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) _load(afterPermission: _askedPermission);
  }

  Future<void> _load({bool afterPermission = false}) async {
    final s = await widget.native.bubbleStatus();
    if (!mounted) return;
    setState(() {
      _on = s['enabled'] == true;
      _permission = s['permission'] == true;
    });
    if (afterPermission && _permission && !_on) {
      _askedPermission = false;
      await _set(true);
    }
  }

  Future<void> _set(bool v) async {
    if (v && !_permission) {
      _askedPermission = true;
      await widget.native.openOverlaySettings();
      return;
    }
    final s = await widget.native.setBubble(v);
    if (!mounted) return;
    setState(() => _on = s['enabled'] == true);
    LimaToast.show(context, _on ? 'Đã bật Bơ nổi' : 'Đã tắt Bơ nổi');
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    Widget tip(IconData i, String t, String d) =>
        Padding(padding: const EdgeInsets.only(bottom: LimaSpace.s), child: SuggestionCard(icon: i, title: t, detail: d));
    return LimaSubPage(title: 'Bơ', children: [
      const Center(child: Companion(state: CompanionState.wave, size: 112)),
      const SizedBox(height: LimaSpace.m),
      LimaToggleRow(
        icon: Symbols.bubble_chart_rounded,
        title: 'Bơ nổi trên màn hình',
        detail: 'Bơ nằm ở mép màn hình, trên mọi ứng dụng\nChạm để xem lời nhắn hôm nay',
        value: _on,
        onChanged: _set,
      ),
      if (!_permission) ...[
        const SizedBox(height: LimaSpace.s),
        Text('Cần quyền Hiển thị trên ứng dụng khác. Bật công tắc để mở màn hình cấp quyền.',
            style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
      ],
      const SizedBox(height: LimaSpace.l),
      const LimaSectionHeader(title: 'Ẩn Bơ khi cần'),
      const SizedBox(height: LimaSpace.s),
      tip(Symbols.close_rounded, 'Kéo vào dấu ×', 'Bơ ẩn đến khi bạn bật lại'),
      tip(Symbols.touch_app_rounded, 'Giữ lâu trên Bơ', 'Ẩn 1 giờ\nẨn đến mai\nTắt Bơ nổi'),
      tip(Symbols.visibility_off_rounded, 'Tự ẩn', 'Khi xem toàn màn hình hoặc chơi game\nKhi đang gõ phím\nKhi quay màn hình\nTừ 23:00 đến 07:00'),
      const SizedBox(height: LimaSpace.m),
      SuggestionCard(
        icon: Symbols.toggle_on_rounded,
        title: 'Ô Cài đặt nhanh Bơ nổi',
        detail: 'Bật tắt bằng một chạm từ thanh thông báo\nKéo thanh thông báo, chạm Sửa, kéo ô Bơ nổi vào',
        onTap: () async {
          final asked = await widget.native.requestTile();
          if (!asked && context.mounted) LimaToast.show(context, 'Kéo thanh thông báo, chạm Sửa, kéo ô Bơ nổi vào', tone: LimaTone.info);
        },
      ),
      const SizedBox(height: LimaSpace.m),
      Text('Bơ hiện lời nhắc và trò chuyện được kể cả khi LiMa đang khóa. Bật Ẩn chi tiết trên widget nếu muốn giấu lời nhắc. Nhật ký và mật khẩu không bao giờ hiện. Bơ không hiện trên màn hình khóa.',
          style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
    ]);
  }
}
