import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/api.dart';
import '../../core/life_native.dart';
import '../../core/providers.dart';
import '../../ui/lima_schedule.dart';

/// Translucent quick-log overlay (QuickLogActivity, entrypoint quickLogMain). Typing or voice; the line goes to
/// POST /life/log with its own id, or to the offline outbox. Closes itself after sending or on a tap outside.
class QuickLogOverlay extends ConsumerStatefulWidget {
  const QuickLogOverlay({super.key});
  @override
  ConsumerState<QuickLogOverlay> createState() => _QuickLogOverlayState();
}

class _QuickLogOverlayState extends ConsumerState<QuickLogOverlay> {
  bool _busy = false;
  String? _msg;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (await ref.read(lifeNativeProvider).launchMic()) _mic();
    });
  }

  Future<void> _mic() async {
    final t = await ref.read(lifeNativeProvider).listen(prompt: 'Bạn vừa làm gì?');
    if (t != null && t.trim().isNotEmpty) await _send(t.trim());
  }

  Future<void> _send(String text) async {
    setState(() => _busy = true);
    try {
      final r = await ref.read(limaApiProvider).post('/life/log', {'id': LimaApi.newId(), 'text': text}) as Map?;
      setState(() => _msg = r?['queued'] == true ? 'Đã lưu, sẽ gửi khi có mạng' : 'Đã ghi');
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await ref.read(lifeNativeProvider).finishActivity();
    } on ApiException catch (e) {
      setState(() => _msg = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => ref.read(lifeNativeProvider).finishActivity(),
        child: SafeArea(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: GestureDetector(
              onTap: () {},
              child: Padding(
                padding: const EdgeInsets.all(LimaSpace.l),
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (_msg != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: LimaSpace.s),
                      child: Text(_msg!, textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.body, fontWeight: FontWeight.w700, color: p.ink)),
                    ),
                  QuickLogBar(onSend: _send, onMic: _mic, busy: _busy),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
