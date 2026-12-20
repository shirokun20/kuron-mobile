import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:pointycastle/export.dart';

/// Pure-Dart 0-WebView extractor for `putarin.xyz`, `putarin.biz`, and
/// `puterin.biz`.
///
/// Flow:
/// 1. GET embed iframe HTML with episode `Referer`.
/// 2. Extract `window.__PX = {"n": "...", "d": "...", "v": "..."}`.
/// 3. GET same-origin `/api/pk?n={n}` with iframe `Referer` -> 64-char hex key.
/// 4. AES-256-GCM decrypt base64 `d` (12-byte IV + ciphertext + 16-byte tag).
/// 5. Parse JSON `{"file": "/api/hls?t=...", "type": "hls"}` and resolve URL.
class PutarinExtractor {
  static bool canHandle(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    return host == 'putarin.xyz' ||
        host.endsWith('.putarin.xyz') ||
        host == 'putarin.biz' ||
        host.endsWith('.putarin.biz') ||
        host == 'puterin.biz' ||
        host.endsWith('.puterin.biz');
  }

  static Future<List<VideoStreamSource>> extract({
    required Dio dio,
    required String embedUrl,
    required String referer,
    String? serverIdPrefix,
    String? serverLabelPrefix,
    CancelToken? cancelToken,
  }) async {
    final embedUri = Uri.tryParse(embedUrl);
    if (embedUri == null || !embedUri.hasAuthority) return const [];

    try {
      final pageResp = await dio.get<String>(
        embedUrl,
        options: Options(
          responseType: ResponseType.plain,
          headers: {'Referer': referer},
        ),
        cancelToken: cancelToken,
      );
      if (pageResp.statusCode != 200) return const [];
      final html = pageResp.data ?? '';

      final pxMatch = RegExp(
        r'window\.__PX\s*=\s*(\{.*?\})\s*;',
        dotAll: true,
      ).firstMatch(html);
      if (pxMatch == null) return const [];

      final pxJson = jsonDecode(pxMatch.group(1)!);
      if (pxJson is! Map) return const [];

      final nonce = pxJson['n']?.toString().trim() ?? '';
      final dataB64 = pxJson['d']?.toString().trim() ?? '';
      if (nonce.isEmpty || dataB64.isEmpty) return const [];

      final pkUri = embedUri.replace(
        path: '/api/pk',
        queryParameters: {'n': nonce},
      );
      final keyResp = await dio.get<String>(
        pkUri.toString(),
        options: Options(
          responseType: ResponseType.plain,
          headers: {'Referer': embedUrl},
        ),
        cancelToken: cancelToken,
      );
      if (keyResp.statusCode != 200) return const [];
      final hexKey = (keyResp.data ?? '').trim();
      final keyBytes = _parseHexKey(hexKey);
      if (keyBytes == null || keyBytes.length != 32) return const [];

      final encryptedBytes = base64Decode(dataB64);
      if (encryptedBytes.length <= 28) return const [];

      final iv = Uint8List.sublistView(encryptedBytes, 0, 12);
      final cipherAndTag = Uint8List.sublistView(encryptedBytes, 12);

      final cipher = GCMBlockCipher(AESEngine())
        ..init(
          false,
          AEADParameters(KeyParameter(keyBytes), 128, iv, Uint8List(0)),
        );
      final plainBytes = cipher.process(cipherAndTag);
      final decoded = jsonDecode(utf8.decode(plainBytes));
      if (decoded is! Map) return const [];

      final rawFile = decoded['file']?.toString().trim() ?? '';
      if (rawFile.isEmpty) return const [];

      final resolvedUrl = embedUri.resolve(rawFile).toString();
      if (!resolvedUrl.startsWith('http://') &&
          !resolvedUrl.startsWith('https://')) {
        return const [];
      }

      final typeStr = decoded['type']?.toString().trim().toLowerCase() ?? 'hls';
      final isHls = typeStr == 'hls' || resolvedUrl.contains('/api/hls');

      final label =
          (serverLabelPrefix != null && serverLabelPrefix.trim().isNotEmpty)
          ? serverLabelPrefix.trim()
          : 'Putarin';

      return [
        VideoStreamSource(
          id: '${serverIdPrefix ?? 'putarin'}-0',
          label: label,
          url: resolvedUrl,
          kind: isHls ? VideoStreamKind.hls : VideoStreamKind.progressive,
          mimeType: isHls ? 'application/vnd.apple.mpegurl' : 'video/mp4',
          referer: embedUrl,
        ),
      ];
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      return const [];
    } catch (_) {
      return const [];
    }
  }

  static Uint8List? _parseHexKey(String hex) {
    if (hex.length != 64) return null;
    try {
      return Uint8List.fromList([
        for (var i = 0; i < hex.length; i += 2)
          int.parse(hex.substring(i, i + 2), radix: 16),
      ]);
    } catch (_) {
      return null;
    }
  }
}
