import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_theme.dart';
import '../../app/theme/lima_tokens.dart';
import 'art.dart';

/// Debug gallery of every art asset, switchable between the light and dark theme.
class ArtGalleryPage extends StatefulWidget {
  const ArtGalleryPage({super.key, this.initialDark});
  final bool? initialDark;

  @override
  State<ArtGalleryPage> createState() => _ArtGalleryPageState();
}

class _ArtGalleryPageState extends State<ArtGalleryPage> {
  bool? _dark;
  var _duotone = true;
  var _live = CompanionState.idle;

  @override
  Widget build(BuildContext context) {
    final dark = _dark ?? widget.initialDark ?? Theme.of(context).brightness == Brightness.dark;
    return Theme(
      data: buildLimaTheme(dark ? Brightness.dark : Brightness.light),
      child: Builder(
        builder: (context) {
          final p = context.lima;
          return Scaffold(
            backgroundColor: p.bg,
            body: LimaBackdrop(
              child: SafeArea(
                child: CustomScrollView(
                  slivers: [
                    SliverToBoxAdapter(child: _bar(context, dark)),
                    ..._section(context, 'Biểu tượng', _icons(context)),
                    ..._section(context, 'Minh họa', _illustrations()),
                    ..._section(context, 'Ảnh đầu trang', _headers()),
                    ..._section(context, 'Bạn đồng hành', _companion()),
                    ..._section(context, 'Nền theo giờ', _skies()),
                    const SliverToBoxAdapter(child: SizedBox(height: LimaSpace.xxl)),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _bar(BuildContext context, bool dark) {
    final p = context.lima;
    Widget btn(LimaIcons icon, String tip, VoidCallback onTap) => Tooltip(
      message: tip,
      child: InkWell(
        borderRadius: BorderRadius.circular(LimaRadius.pill),
        onTap: onTap,
        child: SizedBox.square(
          dimension: LimaSpace.touch,
          child: Center(child: LimaIcon(icon, semanticLabel: tip)),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(LimaSpace.s, LimaSpace.s, LimaSpace.s, 0),
      child: Row(
        children: [
          if (Navigator.of(context).canPop()) btn(LimaIcons.back, 'Quay lại', () => Navigator.of(context).maybePop()),
          const SizedBox(width: LimaSpace.s),
          Expanded(
            child: Text(
              'Bộ hình LiMa',
              style: TextStyle(fontSize: LimaType.rootTitle, fontWeight: FontWeight.w800, color: p.ink),
            ),
          ),
          btn(LimaIcons.sparkle, 'Lớp màu', () => setState(() => _duotone = !_duotone)),
          btn(dark ? LimaIcons.sun : LimaIcons.sleep, dark ? 'Giao diện sáng' : 'Giao diện tối', () => setState(() => _dark = !dark)),
        ],
      ),
    );
  }

  List<Widget> _section(BuildContext context, String title, Widget body) => [
    SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(LimaSpace.screen, LimaSpace.xl, LimaSpace.screen, LimaSpace.m),
        child: Text(
          title,
          style: TextStyle(fontSize: LimaType.section, fontWeight: FontWeight.w700, color: context.lima.ink),
        ),
      ),
    ),
    SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: LimaSpace.screen),
      sliver: SliverToBoxAdapter(child: body),
    ),
  ];

  Widget _card(BuildContext context, Widget child, String label) {
    final p = context.lima;
    return Container(
      padding: const EdgeInsets.all(LimaSpace.m),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(LimaRadius.tile),
        border: Border.all(color: p.border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          child,
          const SizedBox(height: LimaSpace.s),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: LimaType.label, color: p.muted),
          ),
        ],
      ),
    );
  }

  Widget _icons(BuildContext context) => Wrap(
    spacing: LimaSpace.s,
    runSpacing: LimaSpace.s,
    children: [for (final i in LimaIcons.values) SizedBox(width: 92, child: _card(context, LimaIcon(i, size: 30, duotone: _duotone), i.name))],
  );

  Widget _illustrations() => Builder(
    builder: (context) => Wrap(
      spacing: LimaSpace.m,
      runSpacing: LimaSpace.m,
      children: [for (final k in LimaIllustrationKind.values) SizedBox(width: 168, child: _card(context, LimaIllustration(k, width: 144), k.name))],
    ),
  );

  Widget _headers() => Builder(
    builder: (context) => Column(
      children: [
        for (final k in LimaHeaderKind.values)
          Padding(
            padding: const EdgeInsets.only(bottom: LimaSpace.m),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(LimaRadius.card),
              child: ColoredBox(color: context.lima.surface2, child: LimaHeaderArt(k, height: 120)),
            ),
          ),
      ],
    ),
  );

  Widget _companion() => Builder(
    builder: (context) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Center(
          child: Tooltip(
            message: 'Đổi trạng thái',
            child: InkWell(
              borderRadius: BorderRadius.circular(LimaRadius.card),
              onTap: () => setState(() => _live = CompanionState.values[(_live.index + 1) % CompanionState.values.length]),
              child: Padding(
                padding: const EdgeInsets.all(LimaSpace.s),
                child: Companion(state: _live, size: 160),
              ),
            ),
          ),
        ),
        const SizedBox(height: LimaSpace.m),
        for (final a in CompanionAccent.values) ...[
          Wrap(
            spacing: LimaSpace.s,
            runSpacing: LimaSpace.s,
            children: [
              for (final s in CompanionState.values)
                SizedBox(
                  width: 92,
                  child: _card(context, Companion(state: s, size: 64, accent: a), s.name),
                ),
            ],
          ),
          const SizedBox(height: LimaSpace.m),
        ],
      ],
    ),
  );

  Widget _skies() => Builder(
    builder: (context) => Wrap(
      spacing: LimaSpace.m,
      runSpacing: LimaSpace.m,
      children: [
        for (final ph in BackdropPhase.values)
          SizedBox(
            width: 150,
            child: _card(
              context,
              ClipRRect(
                borderRadius: BorderRadius.circular(LimaRadius.block),
                child: SizedBox(height: 220, child: LimaBackdrop(phase: ph, glow: false)),
              ),
              ph.name,
            ),
          ),
      ],
    ),
  );
}
