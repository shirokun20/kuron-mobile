import 'dart:io';

import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:kuron_native/kuron_native.dart';

import '../../../core/utils/native_temp_file.dart';

/// Compresses a full page image to max 1280px longest side, JPEG 85%,
/// for the no-bubble fallback path. Providers map percentage coordinates
/// back to original pixel dimensions using the ORIGINAL page dimensions.
/// Pure Dart (`package:image`); undecodable input returns bytes unchanged.
class FallbackImageHandler {
  FallbackImageHandler({bool Function()? isAndroid})
    : _isAndroid = isAndroid ?? (() => Platform.isAndroid);

  /// Android gate, injectable so unit tests can drive the native path on a
  /// host VM (where `Platform.isAndroid` is always false).
  final bool Function() _isAndroid;

  static const int maxDimension = 1280;

  Uint8List compressPage(Uint8List image) {
    final decoded = img.decodeImage(image);
    if (decoded == null) return image;

    img.Image scaled = decoded;
    final longest = decoded.width > decoded.height
        ? decoded.width
        : decoded.height;
    if (longest > maxDimension) {
      final ratio = maxDimension / longest;
      scaled = img.copyResize(
        decoded,
        width: (decoded.width * ratio).round(),
        height: (decoded.height * ratio).round(),
        interpolation: img.Interpolation.linear,
      );
    }
    return img.encodeJpg(scaled, quality: 85);
  }

  /// Native fast-path for [compressPage]: hands [inputPath] to Kotlin
  /// (`BitmapFactory`, `Dispatchers.IO`) and reads back the compressed JPEG.
  /// Falls back to [compressPage] when off-Android, when native returns
  /// `false`, or when the channel is unavailable/throws. [fallbackBytes]
  /// (the in-memory page bytes) avoids re-reading the file on fallback.
  Future<Uint8List> compressPageFile(
    String inputPath, {
    Uint8List? fallbackBytes,
  }) async {
    if (_isAndroid()) {
      File? tempOut;
      try {
        tempOut = nativeTempOutput('compress');
        final ok = await KuronNative.instance.compressImageFile(
          inputPath: inputPath,
          outputPath: tempOut.path,
          maxDimension: maxDimension,
          quality: 85,
        );
        if (ok && await tempOut.exists()) {
          return await tempOut.readAsBytes();
        }
      } on MissingPluginException {
        // No native channel (unit tests, non-Android embedder) → fallback.
      } catch (_) {
        // Any native failure → pure-Dart fallback below.
      } finally {
        await deleteNativeTempFile(tempOut);
      }
    }
    final bytes = fallbackBytes ?? await File(inputPath).readAsBytes();
    return compressPage(bytes);
  }
}
