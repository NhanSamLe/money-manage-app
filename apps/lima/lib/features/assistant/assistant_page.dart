import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/api.dart';
import '../../core/life_native.dart';
import '../../core/providers.dart';
import '../../ui/art/art.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_feedback.dart';
import '../../ui/lima_schedule.dart';

/// Calls the shared assistant may ask LiMa to perform. Anything else is refused (prompt-injection fence: model
/// output can never reach other endpoints from this app).
bool allowedCall(String method, String path) =>
    (method == 'POST' || method == 'DELETE') && (path.startsWith('/life/') || path == '/ai/memory' || path.startsWith('/ai/memory/')) && !path.contains('..');

class ChatMsg {
  ChatMsg(this.text, this.mine, {this.actions = const []});
  final String text;
  final bool mine;
  final List<Map<String, dynamic>> actions;
}

class AssistantPage extends ConsumerStatefulWidget {
  const AssistantPage({super.key, this.listen = false});

  /// Opened from the "Nói với Bơ" tile / shortcut: start voice input right away.
  final bool listen;
  @override
  ConsumerState<AssistantPage> createState() => _AssistantPageState();
}

class _AssistantPageState extends ConsumerState<AssistantPage> {
  final _msgs = <ChatMsg>[];
  final _done = <String>{};
  bool _busy = false;
  bool _listening = false;

  /// Bơ's face: listening during voice input, thinking while waiting for a reply, otherwise talking.
  CompanionState get mood => _listening ? CompanionState.listening : (_busy ? CompanionState.thinking : CompanionState.talking);

  @override
  void initState() {
    super.initState();
    if (widget.listen) WidgetsBinding.instance.addPostFrameCallback((_) => _mic());
  }

  /// Voice through the system recognizer (no microphone permission for LiMa itself).
  Future<void> _mic() async {
    setState(() => _listening = true);
    String? t;
    try {
      t = await ref.read(lifeNativeProvider).listen(prompt: 'Nói với Bơ');
    } finally {
      if (mounted) setState(() => _listening = false);
    }
    if (t != null && t.trim().isNotEmpty && mounted) await _send(t.trim());
  }

  Future<void> _send(String text) async {
    setState(() {
      _msgs.add(ChatMsg(text, true));
      _busy = true;
    });
    try {
      final history = [for (final m in _msgs.reversed.skip(1).take(6).toList().reversed) {'role': m.mine ? 'user' : 'agent', 'text': m.text.length > 300 ? m.text.substring(0, 300) : m.text}];
      final r = (await ref.read(limaApiProvider).post('/ai/agent', {'text': text, 'context': 'life', 'history': history}, queueOffline: false) as Map).cast<String, dynamic>();
      final actions = [for (final a in (r['actions'] as List? ?? const [])) (a as Map).cast<String, dynamic>()];
      setState(() => _msgs.add(ChatMsg('${r['reply'] ?? ''}', false, actions: actions)));
    } on ApiException catch (e) {
      setState(() => _msgs.add(ChatMsg(e.offline ? 'Mình cần mạng để trả lời. Bạn thử lại khi có kết nối nhé.' : e.message, false)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _run(Map<String, dynamic> a) async {
    final call = (a['call'] as Map).cast<String, dynamic>();
    final method = '${call['method']}';
    final path = '${call['path']}';
    if (!allowedCall(method, path)) return;
    final api = ref.read(limaApiProvider);
    try {
      if (method == 'DELETE') {
        await api.delete(path);
      } else {
        await api.post(path, (call['body'] as Map?)?.cast<String, dynamic>() ?? const {});
      }
      setState(() => _done.add('${a['id']}${a['title']}'));
      refreshLife(ref);
      final undo = (a['undo_call'] as Map?)?.cast<String, dynamic>();
      if (mounted) {
        LimaToast.show(context, 'Đã xong: ${a['title']}', undo: undo == null || !allowedCall('${undo['method']}', '${undo['path']}')
            ? null
            : () async {
                if (undo['method'] == 'DELETE') {
                  await api.delete('${undo['path']}');
                } else {
                  await api.post('${undo['path']}', (undo['body'] as Map?)?.cast<String, dynamic>() ?? const {});
                }
                refreshLife(ref);
              });
      }
    } on ApiException catch (e) {
      if (mounted) LimaToast.show(context, e.message, tone: LimaTone.danger);
    }
  }

  Widget _action(Map<String, dynamic> a) {
    final p = context.lima;
    switch (a['type']) {
      case 'CALL':
        final key = '${a['id']}${a['title']}';
        final lines = [for (final l in (a['lines'] as List? ?? const [])) '$l'];
        return Padding(
          padding: const EdgeInsets.only(top: LimaSpace.s),
          child: LimaCard(
            gradient: LimaGradients.suggestion,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const LimaIconTile(icon: Symbols.auto_awesome_rounded, size: 32, sunrise: true),
                const SizedBox(width: 10),
                Expanded(child: Text('${a['title']}', style: TextStyle(fontSize: LimaType.cardTitleSmall, fontWeight: FontWeight.w700, color: const Color(0xFF1B1630)))),
              ]),
              for (final l in lines) Padding(padding: const EdgeInsets.only(top: 4), child: Text(l, style: const TextStyle(fontSize: 13, color: Color(0xFF3A3450)))),
              const SizedBox(height: LimaSpace.m),
              _done.contains(key)
                  ? Text('Đã thực hiện', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.success))
                  : LimaButton(label: 'Xác nhận', height: 44, onPressed: () => _run(a)),
            ]),
          ),
        );
      case 'ANSWER':
        final d = (a['data'] as Map?)?.cast<String, dynamic>();
        final text = d?['text'] as String?;
        return Padding(padding: const EdgeInsets.only(top: LimaSpace.s), child: LimaCard(child: Text(text ?? 'Mình chưa tra được lịch cho thời gian này.', style: TextStyle(fontSize: LimaType.body, height: 1.5, color: p.ink))));
      case 'ASK':
        return Padding(padding: const EdgeInsets.only(top: 4), child: ChatBubble(text: '${a['question']}', mine: false));
      default:
        return const SizedBox.shrink();
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Scaffold(
      body: LimaBackground(
        child: SafeArea(
          child: Column(children: [
            LimaHeader(
              title: 'Bơ',
              subtitle: _listening ? 'Bơ đang nghe…' : (_busy ? 'Bơ đang nghĩ…' : 'Bạn đồng hành của LiMa'),
              leading: Companion(key: const ValueKey('assistant-companion'), state: mood, size: 44, accent: CompanionAccent.sunrise, animate: LimaAmbient.enabled, semanticLabel: 'Bơ'),
            ),
            Expanded(
              child: _msgs.isEmpty
                  ? Center(
                      child: SingleChildScrollView(
                        child: Padding(
                          padding: const EdgeInsets.all(LimaSpace.xl),
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            Companion(state: _listening ? CompanionState.listening : CompanionState.wave, size: 120, accent: CompanionAccent.sunrise, animate: LimaAmbient.enabled),
                            const SizedBox(height: LimaSpace.m),
                            Text('Nhắn cho Bơ', textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.cardTitle, fontWeight: FontWeight.w700, color: p.ink)),
                            const SizedBox(height: LimaSpace.xs),
                            Text('Xếp lịch, ghi việc, hỏi lịch rảnh', textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                          ]),
                        ),
                      ),
                    )
                  : ListView(padding: const EdgeInsets.symmetric(horizontal: LimaSpace.screen, vertical: LimaSpace.s), children: [
                      for (final m in _msgs) ...[
                        if (m.text.isNotEmpty) ChatBubble(text: m.text, mine: m.mine),
                        for (final a in m.actions) _action(a),
                      ],
                      if (_busy)
                        Padding(
                          key: const ValueKey('assistant-thinking'),
                          padding: const EdgeInsets.symmetric(vertical: LimaSpace.s),
                          child: Row(children: [
                            Companion(state: CompanionState.thinking, size: 32, accent: CompanionAccent.sunrise, animate: LimaAmbient.enabled),
                            const SizedBox(width: LimaSpace.s),
                            Text('Bơ đang nghĩ…', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                          ]),
                        ),
                    ]),
            ),
            Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 16), child: QuickLogBar(onSend: _send, onMic: _mic, busy: _busy)),
          ]),
        ),
      ),
    );
  }
}
