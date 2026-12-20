import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/src/readers/putarin_extractor.dart';
import 'package:pointycastle/export.dart';
import 'package:test/test.dart';

String _encryptPayload({
  required String hexKey,
  required Uint8List iv,
  required String jsonPlaintext,
}) {
  final keyBytes = Uint8List.fromList([
    for (var i = 0; i < hexKey.length; i += 2)
      int.parse(hexKey.substring(i, i + 2), radix: 16),
  ]);
  final cipher = GCMBlockCipher(AESEngine())
    ..init(true, AEADParameters(KeyParameter(keyBytes), 128, iv, Uint8List(0)));
  final input = Uint8List.fromList(utf8.encode(jsonPlaintext));
  final encrypted = cipher.process(input);
  final combined = Uint8List(iv.length + encrypted.length)
    ..setRange(0, iv.length, iv)
    ..setRange(iv.length, iv.length + encrypted.length, encrypted);
  return base64Encode(combined);
}

void main() {
  group('PutarinExtractor', () {
    test('canHandle matches putarin.xyz, putarin.biz and puterin.biz', () {
      expect(
        PutarinExtractor.canHandle('https://putarin.xyz/e/RBYmNWDbup'),
        isTrue,
      );
      expect(
        PutarinExtractor.canHandle('https://putarin.biz/e/abc123'),
        isTrue,
      );
      expect(
        PutarinExtractor.canHandle('https://www.putarin.biz/e/abc123'),
        isTrue,
      );
      expect(
        PutarinExtractor.canHandle('https://puterin.biz/e/abc123'),
        isTrue,
      );
      expect(PutarinExtractor.canHandle('https://example.com/e/abc'), isFalse);
    });

    test('decrypts window.__PX via /api/pk AES-256-GCM to HLS manifest', () async {
      const hexKey =
          '00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff';
      final iv = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]);
      final encryptedB64 = _encryptPayload(
        hexKey: hexKey,
        iv: iv,
        jsonPlaintext:
            '{"file":"/api/hls?t=signed_tok","type":"hls","key":"k"}',
      );

      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final url = options.uri.toString();
            if (url == 'https://putarin.xyz/e/RBYmNWDbup') {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data:
                      '<script>window.__PX={"n":"nonce123","d":"$encryptedB64","v":"34"};</script>',
                ),
              );
            }
            if (url == 'https://putarin.xyz/api/pk?n=nonce123') {
              expect(
                options.headers['Referer'],
                'https://putarin.xyz/e/RBYmNWDbup',
              );
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: hexKey,
                ),
              );
            }
            return handler.resolve(
              Response(requestOptions: options, statusCode: 404, data: ''),
            );
          },
        ),
      );

      final sources = await PutarinExtractor.extract(
        dio: dio,
        embedUrl: 'https://putarin.xyz/e/RBYmNWDbup',
        referer: 'https://anichin.video/nonton/ep-1/',
        serverIdPrefix: 'anichin-0',
        serverLabelPrefix: 'Puterin',
      );

      expect(sources, hasLength(1));
      expect(sources.single.url, 'https://putarin.xyz/api/hls?t=signed_tok');
      expect(sources.single.kind, VideoStreamKind.hls);
      expect(sources.single.mimeType, 'application/vnd.apple.mpegurl');
      expect(sources.single.referer, 'https://putarin.xyz/e/RBYmNWDbup');
      expect(sources.single.label, 'Puterin');
    });
  });
}
