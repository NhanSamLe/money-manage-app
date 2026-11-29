import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image_picker/image_picker.dart';

/// Timetable from a photo: the picture is read ON THE DEVICE (ML Kit, Latin script covers Vietnamese) and only the
/// recognised text goes to the existing AI extraction (POST /integrations/timetable/parse), then to the confirm step.
/// The photo itself is never uploaded.
class TimetableOcr {
  TimetableOcr({ImagePicker? picker, Future<String> Function(String path)? recognize})
      : _picker = picker ?? ImagePicker(),
        _recognize = recognize ?? _mlkit;
  final ImagePicker _picker;
  final Future<String> Function(String path) _recognize;

  static Future<String> _mlkit(String path) async {
    final r = TextRecognizer(script: TextRecognitionScript.latin);
    try {
      return (await r.processImage(InputImage.fromFilePath(path))).text;
    } finally {
      await r.close();
    }
  }

  /// Text of the picked / taken photo, trimmed to what the parse endpoint accepts; null when cancelled or empty.
  Future<String?> pick({required bool camera}) async {
    final f = await _picker.pickImage(source: camera ? ImageSource.camera : ImageSource.gallery, maxWidth: 2400, imageQuality: 90);
    if (f == null) return null;
    final text = (await _recognize(f.path)).trim();
    if (text.isEmpty) return null;
    return text.length > 6000 ? text.substring(0, 6000) : text;
  }
}
