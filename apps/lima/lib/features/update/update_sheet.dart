import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../ui/art/art.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_feedback.dart';
import 'update_check.dart';
import 'update_service.dart';

bool _sheetOpen = false;

/// Silent check when Hôm nay opens: at most once per 12 hours, never shows an error (same as MoMa's Home).
Future<void> maybeAutoCheckForUpdate(BuildContext context, {UpdateService? service}) async {
  final svc = service ?? UpdateService();
  if (!await svc.autoCheckDue()) return;
  try {
    final r = (await svc.check()).release;
    if (r != null && context.mounted) await showUpdateSheet(context, r, svc);
  } catch (_) {
    // Offline, rate-limited or no LiMa release yet: try again at the next due check.
  }
}

/// Cài đặt / Giới thiệu -> "Kiểm tra cập nhật": always asks GitHub and reports the outcome.
Future<void> checkForUpdateManually(BuildContext context, {UpdateService? service}) async {
  final svc = service ?? UpdateService();
  LimaToast.show(context, 'Đang kiểm tra bản cập nhật', tone: LimaTone.info);
  try {
    final status = await svc.check();
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
    final r = status.release;
    if (r == null) {
      await LimaDialog.show(context, title: 'Bạn đang dùng bản mới nhất', message: 'LiMa ${status.installed.version}', primary: 'Đóng', tone: LimaTone.success);
      return;
    }
    await showUpdateSheet(context, r, svc);
  } on UpdateException catch (e) {
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
    await LimaDialog.show(context, title: 'Chưa kiểm tra được', message: e.message, primary: 'Đóng', tone: LimaTone.warning);
  } catch (_) {
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
    await LimaDialog.show(context, title: 'Chưa kiểm tra được', message: 'Không kiểm tra được bản cập nhật.\nBạn thử lại nhé.', primary: 'Đóng', tone: LimaTone.warning);
  }
}

Future<void> showUpdateSheet(BuildContext context, LimaRelease release, UpdateService svc) async {
  if (_sheetOpen) return;
  _sheetOpen = true;
  final p = context.lima;
  try {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: p.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(LimaRadius.card))),
      builder: (_) => UpdateSheet(release: release, svc: svc),
    );
  } finally {
    _sheetOpen = false;
  }
}

enum _Phase { idle, downloading, needsPermission, failed }

/// "Có phiên bản mới": version, size, notes, then download with progress and install.
class UpdateSheet extends StatefulWidget {
  const UpdateSheet({super.key, required this.release, required this.svc});
  final LimaRelease release;
  final UpdateService svc;
  @override
  State<UpdateSheet> createState() => _UpdateSheetState();
}

class _UpdateSheetState extends State<UpdateSheet> with WidgetsBindingObserver {
  _Phase _phase = _Phase.idle;
  double? _progress;
  File? _apk;
  String? _error;
  bool _waitingForSettings = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Back from the "install unknown apps" settings: try the installer again.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _waitingForSettings) {
      _waitingForSettings = false;
      _install();
    }
  }

  Future<void> _update() async {
    if (_apk != null && _apk!.existsSync()) return _install();
    setState(() {
      _phase = _Phase.downloading;
      _progress = null;
      _error = null;
    });
    try {
      _apk = await widget.svc.download(widget.release, onProgress: (p) {
        if (mounted) setState(() => _progress = p);
      });
      await _install();
    } on UpdateException catch (e) {
      if (mounted) {
        setState(() {
          _phase = _Phase.failed;
          _error = e.message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _phase = _Phase.failed;
          _error = 'Không tải được bản cập nhật.\nBạn thử lại nhé.';
        });
      }
    }
  }

  Future<void> _install() async {
    final apk = _apk;
    if (apk == null) return;
    final outcome = await widget.svc.install(apk);
    if (!mounted) return;
    switch (outcome) {
      case InstallOutcome.started:
        Navigator.of(context).pop();
      case InstallOutcome.needsPermission:
        setState(() => _phase = _Phase.needsPermission);
      case InstallOutcome.wrongPackage:
        _apk = null;
        setState(() {
          _phase = _Phase.failed;
          _error = 'Tệp tải về không phải LiMa nên không được cài.';
        });
      case InstallOutcome.failed:
        setState(() {
          _phase = _Phase.failed;
          _error = 'Không mở được trình cài đặt.\nBạn thử lại nhé.';
        });
    }
  }

  Future<void> _openSettings() async {
    _waitingForSettings = true;
    await widget.svc.openInstallPermissionSettings();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final r = widget.release;
    final downloading = _phase == _Phase.downloading;
    final permission = _phase == _Phase.needsPermission;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(LimaSpace.screen, LimaSpace.m, LimaSpace.screen, LimaSpace.l),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: p.border, borderRadius: BorderRadius.circular(2)))),
          const SizedBox(height: LimaSpace.l),
          Row(children: [
            Container(
              width: 48,
              height: 48,
              alignment: Alignment.center,
              decoration: BoxDecoration(gradient: LimaGradients.sunrise, borderRadius: BorderRadius.circular(LimaRadius.block)),
              child: const LimaIcon(LimaIcons.sync, color: Colors.white, size: 26, duotone: false),
            ),
            const SizedBox(width: LimaSpace.m),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Có phiên bản mới ${r.versionName}', style: TextStyle(fontSize: LimaType.subTitle, fontWeight: FontWeight.w800, color: p.ink)),
                if (r.apkSize > 0) Text('Dung lượng khoảng ${formatMegabytes(r.apkSize)}', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
              ]),
            ),
          ]),
          const SizedBox(height: LimaSpace.l),
          if (r.notes.isNotEmpty) ...[
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .4),
              child: Container(
                padding: const EdgeInsets.all(LimaSpace.l),
                decoration: BoxDecoration(color: p.primarySoft, borderRadius: BorderRadius.circular(LimaRadius.block)),
                child: SingleChildScrollView(child: Text(r.notes, style: TextStyle(fontSize: LimaType.body, color: p.ink, height: 1.45))),
              ),
            ),
            const SizedBox(height: LimaSpace.l),
          ],
          if (downloading) ...[
            LinearProgressIndicator(key: const ValueKey('update-progress'), value: _progress, borderRadius: BorderRadius.circular(LimaRadius.s), color: p.primary, backgroundColor: p.primarySoft),
            const SizedBox(height: LimaSpace.s),
            Text(_progress == null ? 'Đang tải bản cập nhật' : 'Đang tải ${(_progress! * 100).clamp(0, 100).round()}%', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
            const SizedBox(height: LimaSpace.l),
          ],
          if (permission) ...[
            Text('Bạn cần cho phép cài ứng dụng từ LiMa.\nMở cài đặt, bật "Cho phép từ nguồn này" rồi quay lại LiMa.', style: TextStyle(fontSize: LimaType.body, color: p.ink, height: 1.45)),
            const SizedBox(height: LimaSpace.l),
          ],
          if (_phase == _Phase.failed && _error != null) ...[
            Text(_error!, style: TextStyle(fontSize: LimaType.body, color: p.danger, height: 1.4)),
            const SizedBox(height: LimaSpace.l),
          ],
          Row(children: [
            Expanded(child: LimaButton(key: const ValueKey('update-later'), label: 'Để sau', kind: LimaButtonKind.outline, height: 48, onPressed: () => Navigator.of(context).pop())),
            const SizedBox(width: LimaSpace.m),
            Expanded(
              child: LimaButton(
                key: const ValueKey('update-primary'),
                label: permission ? 'Mở cài đặt' : (_phase == _Phase.failed ? 'Thử lại' : 'Cập nhật ngay'),
                height: 48,
                busy: downloading,
                onPressed: permission ? _openSettings : _update,
              ),
            ),
          ]),
        ]),
      ),
    );
  }
}
