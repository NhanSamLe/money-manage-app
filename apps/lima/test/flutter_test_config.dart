import 'dart:async';

import 'package:lima/ui/lima_basics.dart';

/// Runs before every test file: looping ambient art (Hôm nay sky, companion idle) is still in widget tests so
/// pumpAndSettle can settle. The art kit's own tests drive the widgets directly and are unaffected.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  LimaAmbient.enabled = false;
  await testMain();
}
