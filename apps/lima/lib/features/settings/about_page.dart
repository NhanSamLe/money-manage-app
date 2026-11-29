import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/api.dart' show NetDiag, NetFailure;
import '../../core/format.dart';
import '../../core/providers.dart';
import '../../ui/art/art.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_feedback.dart';
import '../../ui/lima_logo.dart';
import '../../ui/lima_page.dart';
import '../update/update_sheet.dart';

export '../update/update_check.dart' show LimaRelease;

const _owner = 'Lê Đào Nhân Sâm';
const _copyright = '© 2026 Lê Đào Nhân Sâm. Bảo lưu mọi quyền.';

/// Installed version "1.0.0 (bản 1)".
final appVersionProvider = FutureProvider<({String name, int build})>((ref) async {
  try {
    final i = await PackageInfo.fromPlatform();
    return (name: i.version, build: int.tryParse(i.buildNumber) ?? 0);
  } catch (_) {
    return (name: '1.0.0', build: 0);
  }
});

/// "Kiểm tra cập nhật" (Cài đặt, Giới thiệu): the in-app updater, same flow as MoMa.
Future<void> checkForUpdate(BuildContext context, WidgetRef ref) => checkForUpdateManually(context);

/// The app icon: the LiMa logo (same as the launcher icon).
class LimaAppIcon extends StatelessWidget {
  const LimaAppIcon({super.key, this.size = 88});
  final double size;
  @override
  Widget build(BuildContext context) => LimaLogo(size: size);
}

/// "Giới thiệu LiMa": same sections and order as MoMa's "Giới thiệu MoMa" (brand, version, what LiMa is, features,
/// information with legal documents and open-source licences), plus LiMa's privacy facts and the update check.
class AboutPage extends ConsumerWidget {
  const AboutPage({super.key});

  void _openLicenses(BuildContext context, ({String name, int build})? v) => showLicensePage(
        context: context,
        applicationName: 'LiMa — Life Manage',
        applicationVersion: v == null ? null : 'Phiên bản ${v.name} (bản ${v.build})',
        applicationIcon: const Padding(padding: EdgeInsets.all(LimaSpace.m), child: LimaAppIcon(size: 64)),
        applicationLegalese: '$_copyright\nLiMa sử dụng các thư viện mã nguồn mở dưới đây.\nXin cảm ơn cộng đồng đã đóng góp.',
      );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.lima;
    final v = ref.watch(appVersionProvider).value;
    return LimaSubPage(title: 'Giới thiệu LiMa', children: [
      const SizedBox(height: LimaSpace.m),
      const Center(child: LimaAppIcon(size: 96)),
      const SizedBox(height: LimaSpace.l),
      Text('LiMa — Life Manage', textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.rootTitle, fontWeight: FontWeight.w800, letterSpacing: -.3, color: p.ink)),
      const SizedBox(height: LimaSpace.xs),
      Text('Quản lý thời gian và cuộc sống', textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.body, color: p.muted)),
      const SizedBox(height: LimaSpace.m),
      Center(
        child: Container(
          key: const ValueKey('about-version'),
          padding: const EdgeInsets.symmetric(horizontal: LimaSpace.m, vertical: 6),
          decoration: BoxDecoration(color: p.primarySoft, borderRadius: BorderRadius.circular(LimaRadius.pill)),
          child: Text(v == null ? 'Phiên bản' : 'Phiên bản ${v.name} (bản ${v.build})',
              style: TextStyle(fontSize: LimaType.caption, fontWeight: FontWeight.w700, color: p.primaryInk)),
        ),
      ),
      const SizedBox(height: LimaSpace.xl),
      const _Label('LiMa là gì'),
      LimaCard(
        child: Text(
          'LiMa giúp bạn sắp xếp một ngày cân bằng: lịch tự xếp vào chỗ trống, thói quen, nhật ký riêng tư và tổng kết '
          'mỗi tuần. Bơ, bạn đồng hành của LiMa, nghe bạn kể rồi ghi lại giúp bằng tiếng Việt.',
          style: TextStyle(fontSize: LimaType.body, height: 1.55, color: p.ink),
        ),
      ),
      const SizedBox(height: LimaSpace.l),
      const _Label('Tính năng chính'),
      const _Card(indent: LimaSpace.l + 52 + LimaSpace.m, children: [
        _Feature(art: LimaFeatureArt.calendar, title: 'Lịch tự sắp xếp', body: 'Việc cần làm được xếp vào chỗ trống trong ngày.'),
        _Feature(art: LimaFeatureArt.habits, title: 'Thói quen và chuỗi ngày', body: 'Đánh dấu mỗi ngày, xem chuỗi ngày liên tiếp.'),
        _Feature(art: LimaFeatureArt.journal, title: 'Nhật ký riêng tư', body: 'Mã hóa ngay trên máy trước khi gửi đi.'),
        _Feature(art: LimaFeatureArt.companion, title: 'Bơ, bạn đồng hành', body: 'Nhắn hoặc nói để ghi lại, hỏi lịch, nhận gợi ý.'),
        _Feature(art: LimaFeatureArt.review, title: 'Tổng kết', body: 'Thời gian, năng lượng, giấc ngủ theo tuần và tháng.'),
      ]),
      const SizedBox(height: LimaSpace.l),
      const _Label('Quyền riêng tư'),
      const _Card(children: [
        _InfoRow(icon: LimaIcons.profile, title: 'Dùng chung tài khoản với MoMa', subtitle: 'Cài đặt của LiMa riêng với MoMa'),
        _InfoRow(icon: LimaIcons.vault, title: 'Nhật ký và két mật khẩu', subtitle: 'Mã hóa ngay trên máy\nKhóa không bao giờ rời máy'),
        _InfoRow(icon: LimaIcons.shield, title: 'Không quảng cáo, không theo dõi', subtitle: 'Không bán dữ liệu cho bên thứ ba'),
      ]),
      const SizedBox(height: LimaSpace.l),
      const _Label('Thông tin'),
      _Card(children: [
        const _InfoRow(icon: LimaIcons.profile, title: 'Nhà phát triển', subtitle: _owner),
        const _InfoRow(icon: LimaIcons.shield, title: 'Bản quyền', subtitle: _copyright),
        _InfoRow(icon: LimaIcons.task, title: 'Điều khoản sử dụng', onTap: () => _showDoc(context, 'Điều khoản sử dụng', _termsSections)),
        _InfoRow(icon: LimaIcons.vault, title: 'Chính sách quyền riêng tư', onTap: () => _showDoc(context, 'Chính sách quyền riêng tư', _privacySections)),
        _InfoRow(key: const ValueKey('about-licenses'), icon: LimaIcons.settings, title: 'Giấy phép mã nguồn mở', onTap: () => _openLicenses(context, v)),
      ]),
      const SizedBox(height: LimaSpace.l),
      const _Label('Cập nhật'),
      _Card(children: [
        _InfoRow(
          key: const ValueKey('about-update'),
          icon: LimaIcons.sync,
          title: 'Kiểm tra cập nhật',
          subtitle: 'Tải và cài phiên bản LiMa mới nhất',
          onTap: () => checkForUpdate(context, ref),
        ),
      ]),
      const SizedBox(height: LimaSpace.l),
      const _Label('Kết nối máy chủ'),
      const ServerStatusCard(),
      const SizedBox(height: LimaSpace.xl),
      Text('Làm tại Việt Nam', textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
    ]);
  }
}

class _Label extends StatelessWidget {
  const _Label(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(LimaSpace.xs, 0, 0, LimaSpace.s),
        child: Text(text, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: context.lima.muted)),
      );
}

class _Feature extends StatelessWidget {
  const _Feature({required this.art, required this.title, required this.body});
  final LimaFeatureArt art;
  final String title;
  final String body;
  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: LimaSpace.l, vertical: LimaSpace.m),
      child: Row(children: [
        LimaFeatureIcon(art, size: 52),
        const SizedBox(width: LimaSpace.m),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: TextStyle(fontSize: LimaType.cardTitleSmall, fontWeight: FontWeight.w700, color: p.ink)),
            const SizedBox(height: 2),
            Text(body, style: TextStyle(fontSize: LimaType.caption, height: 1.4, color: p.muted)),
          ]),
        ),
      ]),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({super.key, required this.children, this.indent = LimaSpace.l + LimaIconSpec.tileSize + LimaSpace.m});
  final List<Widget> children;
  final double indent;
  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Container(
      decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(LimaRadius.card), border: LimaShadow.outline(p), boxShadow: LimaShadow.card(p)),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: Column(children: [
          for (final (i, c) in children.indexed) ...[c, if (i < children.length - 1) Divider(height: 1, indent: indent, color: p.border)],
        ]),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({super.key, required this.icon, required this.title, this.subtitle, this.onTap});
  final LimaIcons icon;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: LimaSpace.l, vertical: LimaSpace.m),
        child: Row(children: [
          LimaListIcon.art(icon),
          const SizedBox(width: LimaSpace.m),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: TextStyle(fontSize: LimaType.cardTitleSmall, fontWeight: FontWeight.w700, color: p.ink)),
              if (subtitle != null) ...[
                const SizedBox(height: 2),
                Text(subtitle!, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
              ],
            ]),
          ),
          if (onTap != null) ...[const SizedBox(width: LimaSpace.s), Icon(Symbols.chevron_right_rounded, color: p.muted)],
        ]),
      ),
    );
  }
}

const _termsSections = <(String, String)>[
  ('Phạm vi', 'LiMa là công cụ sắp xếp thời gian, thói quen và ghi chép cá nhân. LiMa không thay thế lời khuyên y tế hay tâm lý.'),
  ('Tài khoản của bạn', 'Bạn chịu trách nhiệm bảo mật thông tin đăng nhập và thiết bị. Hãy đăng xuất khi dùng chung máy và báo ngay nếu nghi ngờ bị truy cập trái phép.'),
  ('Mật khẩu chính và mã PIN', 'Khóa nhật ký và két mật khẩu chỉ nằm trên máy của bạn. Quên mật khẩu chính thì không ai khôi phục được nội dung đã mã hóa.'),
  ('Bơ, bạn đồng hành', 'Gợi ý của Bơ chỉ mang tính tham khảo, không phải tư vấn y tế, tâm lý hay pháp lý.'),
  ('Sử dụng hợp lệ', 'Không dùng LiMa cho mục đích trái pháp luật, không can thiệp hay khai thác lỗi của hệ thống.'),
  ('Thay đổi', 'Điều khoản có thể được cập nhật theo phiên bản ứng dụng. Tiếp tục sử dụng nghĩa là bạn đồng ý với phiên bản mới nhất.'),
];

const _privacySections = <(String, String)>[
  ('Nơi lưu dữ liệu', 'Dữ liệu được lưu trong cơ sở dữ liệu riêng của chủ sở hữu ứng dụng, được bảo vệ bằng phân quyền theo từng tài khoản.'),
  ('Nhật ký và két mật khẩu', 'Nội dung được mã hóa ngay trên máy trước khi gửi đi. Máy chủ chỉ giữ bản đã mã hóa và không bao giờ có khóa.'),
  ('Vị trí và sức khỏe', 'Vị trí chỉ dùng khi bạn check-in hoặc bật tự check-in. Health Connect chỉ đọc số liệu tổng theo ngày, mỗi quyền đều tùy chọn.'),
  ('Bơ, bạn đồng hành', 'Khi bạn trò chuyện với Bơ, nội dung cần thiết được gửi tới DeepSeek chỉ để tạo câu trả lời và không được lưu trữ lại.'),
  ('Không quảng cáo, không theo dõi', 'LiMa không hiển thị quảng cáo, không bán dữ liệu và không tích hợp công cụ theo dõi hay phân tích hành vi của bên thứ ba.'),
  ('Quyền của bạn', 'Bạn có toàn quyền với dữ liệu của mình: xem, chỉnh sửa hoặc yêu cầu xóa bất cứ lúc nào.'),
];

Future<void> _showDoc(BuildContext context, String title, List<(String, String)> sections) {
  final p = context.lima;
  return showLimaSheet<void>(
    context,
    title: title,
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Cập nhật lần cuối: 2026', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
      const SizedBox(height: LimaSpace.m),
      for (final (i, s) in sections.indexed) ...[
        Text('${i + 1}. ${s.$1}', style: TextStyle(fontSize: LimaType.cardTitle, fontWeight: FontWeight.w700, color: p.ink)),
        const SizedBox(height: LimaSpace.xs),
        Text(s.$2, style: TextStyle(fontSize: LimaType.body, height: 1.5, color: p.muted)),
        const SizedBox(height: LimaSpace.m),
      ],
    ]),
  );
}

/// Sáng / Tối / Theo hệ thống, stored on this phone (LiMa's own setting).
class ThemeModeNotifier extends Notifier<ThemeMode> {
  static ThemeMode initial = ThemeMode.system;
  @override
  ThemeMode build() => initial;

  Future<void> set(ThemeMode m) async {
    state = m;
    try {
      await ref.read(limaApiProvider).store.write('theme_mode', m.name);
    } catch (_) {}
  }

  static ThemeMode parse(String? v) => ThemeMode.values.firstWhere((m) => m.name == v, orElse: () => ThemeMode.system);
}

final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(ThemeModeNotifier.new);

const themeLabels = {ThemeMode.light: 'Sáng', ThemeMode.dark: 'Tối', ThemeMode.system: 'Theo hệ thống'};

/// Owner-facing name of a network failure kind (diagnostics only).
String netFailureLabel(NetFailure? k) => switch (k) {
      null => 'Không có',
      NetFailure.dns => 'DNS: không tìm thấy địa chỉ máy chủ',
      NetFailure.timeout => 'Hết thời gian chờ',
      NetFailure.connect => 'Kết nối: máy chủ không nhận kết nối',
      NetFailure.tls => 'Kết nối bảo mật (TLS) thất bại',
      NetFailure.reset => 'Kết nối bị ngắt giữa chừng',
      NetFailure.other => 'Lỗi kết nối khác',
    };

/// Which server address is in use, the last successful contact and the last network error. The address itself is
/// never shown. "Kiểm tra kết nối" asks both addresses again.
class ServerStatusCard extends ConsumerWidget {
  const ServerStatusCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final api = ref.watch(limaApiProvider);
    return ValueListenableBuilder<NetDiag>(
      valueListenable: api.bases.diag,
      builder: (context, d, _) {
        final ok = d.lastOk;
        final errAt = d.lastErrorAt;
        return _Card(key: const ValueKey('about-server'), children: [
          _InfoRow(icon: LimaIcons.link, title: 'Máy chủ đang dùng', subtitle: d.onFallback ? 'Máy chủ dự phòng' : 'Máy chủ chính'),
          _InfoRow(icon: LimaIcons.clock, title: 'Liên lạc thành công gần nhất', subtitle: ok == null ? 'Chưa có trong lần mở này' : Fmt.time(ok)),
          _InfoRow(icon: LimaIcons.offline, title: 'Lỗi mạng gần nhất', subtitle: errAt == null ? netFailureLabel(null) : '${netFailureLabel(d.lastError)}\nLúc ${Fmt.time(errAt)}'),
          _InfoRow(
            icon: LimaIcons.sync,
            title: 'Kiểm tra kết nối',
            onTap: () async {
              final reached = await api.probe();
              if (context.mounted) {
                LimaToast.show(context, reached ? 'Đã kết nối được máy chủ' : 'Chưa kết nối được máy chủ. LiMa sẽ tự thử lại.',
                    tone: reached ? LimaTone.success : LimaTone.danger);
              }
            },
          ),
        ]);
      },
    );
  }
}
