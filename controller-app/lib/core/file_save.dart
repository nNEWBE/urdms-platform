import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

/// Prompts the user to save a downloaded file across Web, Android, and Desktop platforms.
/// Returns the saved URI string if saved, or null if the user cancelled.
Future<String?> saveDownloadedFile(String fileName, Uint8List bytes) async {
  final uri = await FilePicker.saveFile(
    dialogTitle: 'Save downloaded file',
    fileName: fileName,
    bytes: bytes,
  );
  return uri?.toString();
}
