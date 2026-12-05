import 'dart:io';
import 'dart:typed_data';

/// Temp-file helpers for native image ops (`kuron_native`).
///
/// Native image methods (`compressImageFile`, `buildBubbleMosaicFile`,
/// `decodeStaticPreviewFile`) work on file paths — never on large in-memory
/// buffers — so Dart callers stage a unique temp output path, hand it to the
/// channel, read back the (much smaller) JPEG, and delete the temp file.
File nativeTempOutput(String prefix) {
  final stamp = DateTime.now().microsecondsSinceEpoch;
  return File('${Directory.systemTemp.path}/kuron_${prefix}_$stamp.jpg');
}

/// Stages [bytes] as a temp input file for native ops that only accept an
/// `inputPath` (e.g. network bytes decoded via `decodeStaticPreviewFile`).
Future<File> writeNativeTempInput(Uint8List bytes, String prefix) async {
  final file = nativeTempOutput(prefix);
  await file.writeAsBytes(bytes);
  return file;
}

/// Best-effort temp-file cleanup for `finally` blocks. Never throws.
Future<void> deleteNativeTempFile(File? file) async {
  if (file == null) return;
  try {
    if (await file.exists()) await file.delete();
  } catch (_) {
    // Temp cleanup must never mask the real result.
  }
}
