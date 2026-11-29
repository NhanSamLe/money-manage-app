import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lima/app/theme/lima_theme.dart';
import 'package:lima/ui/art/art.dart';
import 'package:lima/ui/art/art_gallery_page.dart';
import 'package:lima/ui/art/art_model.dart';
import 'package:material_ui/material_ui.dart';

String kebab(String s) => s.replaceAllMapped(RegExp('([a-z0-9])([A-Z])'), (m) => '${m[1]}-${m[2]}').toLowerCase();

Set<String> svgNames(String dir) =>
    Directory('assets/brand/$dir').listSync().whereType<File>().map((f) => f.uri.pathSegments.last).where((n) => n.endsWith('.svg')).toSet();

Widget app(Widget child, {Brightness b = Brightness.light, bool still = false}) => MaterialApp(
  theme: buildLimaTheme(b),
  home: MediaQuery(
    data: MediaQueryData(size: const Size(400, 800), disableAnimations: still),
    child: Scaffold(body: child),
  ),
);

void main() {
  group('art assets', () {
    test('every generated drawing has its SVG source file and the reverse', () {
      expect(svgNames('icons'), {for (final i in LimaIcons.values) '${kebab(i.name)}.svg'});
      expect(svgNames('illustrations'), {for (final k in LimaIllustrationKind.values) '${kebab(k.name)}.svg'});
      expect(svgNames('headers'), {for (final k in LimaHeaderKind.values) 'header-${kebab(k.name)}.svg'});
    });

    test('SVG files are small, well formed and free of text and external references', () {
      var total = 0;
      for (final dir in ['icons', 'illustrations', 'headers', 'companion']) {
        for (final n in svgNames(dir)) {
          final s = File('assets/brand/$dir/$n').readAsStringSync();
          total += s.length;
          expect(s.trimLeft().startsWith('<svg xmlns="http://www.w3.org/2000/svg"'), isTrue, reason: n);
          expect(s.trimRight().endsWith('</svg>'), isTrue, reason: n);
          expect(RegExp('<path').allMatches(s).length, RegExp('/>').allMatches(s).length - RegExp('<stop').allMatches(s).length, reason: n);
          expect(s.contains('<text'), isFalse, reason: n);
          expect(s.contains('href'), isFalse, reason: n);
        }
      }
      expect(total, lessThan(400 * 1024));
      expect(File('assets/brand/src/build.mjs').existsSync(), isTrue);
    });

    test('companion: every state has an SVG per accent and widget PNG frames within budget', () {
      final states = CompanionState.values.map((e) => kebab(e.name));
      expect(CompanionState.values.length, 12);
      expect(svgNames('companion'), {
        for (final s in states)
          for (final a in ['sunrise', 'emerald']) '$s-$a.svg',
      });
      final pngs = Directory('assets/brand/companion/png').listSync().whereType<File>().toList();
      final names = pngs.map((f) => f.uri.pathSegments.last).toSet();
      for (final s in states) {
        for (final a in ['sunrise', 'emerald']) {
          for (final px in [96, 192, 288]) {
            expect(names, contains('$s-$a-$px.png'));
          }
        }
      }
      for (final f in pngs) {
        expect(f.readAsBytesSync().sublist(1, 4), 'PNG'.codeUnits, reason: f.path);
      }
      expect(pngs.fold<int>(0, (n, f) => n + f.lengthSync()), lessThan(600 * 1024));
    });

    test('icon set covers at least 48 icons plus active and inactive nav icons', () {
      expect(LimaIcons.values.length, greaterThanOrEqualTo(48));
      for (final n in ['navToday', 'navCalendar', 'navHabits', 'navReview']) {
        expect(LimaIcons.values.map((e) => e.name), containsAll([n, '${n}Active']));
      }
    });

    test('every shape builds a non-empty path inside its drawing', () {
      void check(String name, ArtDrawing d, double slack) {
        for (final s in d.shapes) {
          final r = artPath(s).getBounds();
          expect(r.isEmpty && s.stroke == null, isFalse, reason: name);
          expect(r.left >= -d.width * slack && r.right <= d.width * (1 + slack), isTrue, reason: '$name $r');
          expect(r.top >= -d.height * slack && r.bottom <= d.height * (1 + slack), isTrue, reason: '$name $r');
          for (final p in [s.fill, s.stroke]) {
            if (p?.gradient != null) expect(p!.gradient, lessThan(d.gradients.length), reason: name);
          }
        }
      }

      for (final i in LimaIcons.values) {
        check(i.name, i.art, 0);
        expect(i.art.width, 24);
      }
      for (final k in LimaIllustrationKind.values) {
        check(k.name, k.art, .5);
      }
      for (final k in LimaHeaderKind.values) {
        check(k.name, k.art, .5);
      }
      for (final s in CompanionState.values) {
        for (final p in [s.sunrise, s.emerald]) {
          for (final d in [p.body, p.eyes, p.face, p.props]) {
            check(s.name, d, .1);
          }
        }
      }
    });

    test('backdrop follows the time of day', () {
      const b = Brightness.light;
      expect(BackdropSky.at(6.5, b).top, Color(BackdropPhase.dawn.light.top));
      expect(BackdropSky.at(12.5, b).top, Color(BackdropPhase.midday.light.top));
      expect(BackdropSky.at(18, b).top, Color(BackdropPhase.sunset.light.top));
      expect(BackdropSky.at(23, Brightness.dark).top, Color(BackdropPhase.night.dark.top));
      expect(BackdropSky.at(23, Brightness.dark).stars, 1);
      expect(BackdropSky.at(3, Brightness.dark).top, Color(BackdropPhase.night.dark.top));
      expect(BackdropSky.at(9, b).top, Color(BackdropPhase.dawn.light.top)); // dawn holds through the morning
      final mid = BackdropSky.at(11, b).top; // then blends into midday
      expect(mid, isNot(Color(BackdropPhase.dawn.light.top)));
      expect(mid, isNot(Color(BackdropPhase.midday.light.top)));
    });
  });

  group('art widgets', () {
    for (final b in Brightness.values) {
      testWidgets('every icon, illustration and header paints ($b)', (tester) async {
        await tester.pumpWidget(
          app(
            SingleChildScrollView(
              child: Column(
                children: [
                  Wrap(
                    children: [
                      for (final i in LimaIcons.values) LimaIcon(i),
                      for (final i in LimaIcons.values) LimaIcon(i, duotone: false, size: 16, color: Colors.teal),
                    ],
                  ),
                  for (final k in LimaIllustrationKind.values) LimaIllustration(k, width: 120),
                  for (final k in LimaHeaderKind.values) LimaHeaderArt(k, height: 80),
                ],
              ),
            ),
            b: b,
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);
        expect(find.byType(LimaIcon), findsNWidgets(LimaIcons.values.length * 2));
      });
    }

    testWidgets('companion paints every state in both accents and themes', (tester) async {
      for (final b in Brightness.values) {
        await tester.pumpWidget(
          app(
            Wrap(
              children: [
                for (final s in CompanionState.values)
                  for (final a in CompanionAccent.values) Companion(state: s, accent: a, size: 48),
              ],
            ),
            b: b,
          ),
        );
        await tester.pump(const Duration(seconds: 3, milliseconds: 700)); // through a blink
        expect(tester.takeException(), isNull);
        expect(find.byType(Companion), findsNWidgets(24));
      }
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('companion breathes, bounces on a state change, and is still with reduced motion', (tester) async {
      await tester.pumpWidget(app(const Companion(semanticLabel: 'Bạn đồng hành')));
      expect(tester.hasRunningAnimations, isTrue);
      expect(find.bySemanticsLabel('Bạn đồng hành'), findsOneWidget);
      await tester.pumpWidget(app(const Companion(state: CompanionState.celebrate)));
      await tester.pump(const Duration(milliseconds: 150));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(app(const Companion(state: CompanionState.sleepy), still: true));
      await tester.pump(const Duration(seconds: 1));
      expect(tester.hasRunningAnimations, isFalse);
      await tester.pumpWidget(app(const Companion(state: CompanionState.proud), still: true));
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('icon size follows IconTheme and a semantic label is exposed', (tester) async {
      await tester.pumpWidget(
        app(
          const IconTheme(
            data: IconThemeData(size: 40),
            child: LimaIcon(LimaIcons.journal, semanticLabel: 'Nhật ký'),
          ),
        ),
      );
      expect(tester.getSize(find.byType(LimaIcon)), const Size(40, 40));
      expect(find.bySemanticsLabel('Nhật ký'), findsOneWidget);
    });

    testWidgets('backdrop animates, and stays still when animations are disabled', (tester) async {
      await tester.pumpWidget(app(const LimaBackdrop(child: SizedBox.expand())));
      await tester.pump(const Duration(seconds: 1));
      expect(tester.hasRunningAnimations, isTrue);
      await tester.pumpWidget(
        app(
          const LimaBackdrop(phase: BackdropPhase.night, child: SizedBox.expand()),
          b: Brightness.dark,
          still: true,
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1)); // MaterialApp's own theme crossfade
      expect(tester.hasRunningAnimations, isFalse);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('illustration does not animate in when animations are disabled', (tester) async {
      await tester.pumpWidget(app(const LimaIllustration(LimaIllustrationKind.allDone), still: true));
      expect(tester.hasRunningAnimations, isFalse);
    });

    for (final dark in [false, true]) {
      testWidgets('art gallery renders (dark: $dark)', (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 2.6;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildLimaTheme(),
            home: ArtGalleryPage(initialDark: dark),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);
        expect(find.text('Bộ hình LiMa'), findsOneWidget);
        await tester.tap(find.byTooltip(dark ? 'Giao diện sáng' : 'Giao diện tối'));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byTooltip(dark ? 'Giao diện tối' : 'Giao diện sáng'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });
    }
  });
}
