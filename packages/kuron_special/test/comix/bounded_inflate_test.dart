import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_special/src/comix/bounded_inflate.dart';

void main() {
  group('BoundedInflate.inflateRawBounded', () {
    test('inflates valid raw DEFLATE bytes to expected UTF-8 JSON', () {
      const payload = '{"ok":true,"items":[1,2,3]}';
      final compressed = Uint8List.fromList(
        ZLibCodec(raw: true).encode(utf8.encode(payload)),
      );

      final inflated = BoundedInflate.inflateRawBounded(compressed);

      expect(utf8.decode(inflated), payload);
    });

    test('throws FormatException when decompressed output exceeds cap', () {
      final large = Uint8List.fromList(List<int>.filled(4096, 0x41));
      final compressed = Uint8List.fromList(ZLibCodec(raw: true).encode(large));

      expect(
        () => BoundedInflate.inflateRawBounded(compressed, maxOutputBytes: 128),
        throwsA(isA<FormatException>()),
      );
    });

    test('throws FormatException on empty raw DEFLATE input', () {
      expect(
        () => BoundedInflate.inflateRawBounded(Uint8List(0)),
        throwsA(isA<FormatException>()),
      );
    });

    test('throws FormatException on corrupt raw DEFLATE input', () {
      final corrupt = Uint8List.fromList([0xff, 0xfe, 0x00, 0x01, 0x02]);

      expect(
        () => BoundedInflate.inflateRawBounded(corrupt),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects maxOutputBytes above the hard 16 MiB ceiling', () {
      final compressed = Uint8List.fromList(
        ZLibCodec(raw: true).encode(utf8.encode('{}')),
      );

      expect(
        () => BoundedInflate.inflateRawBounded(
          compressed,
          maxOutputBytes: BoundedInflate.defaultMaxOutputBytes + 1,
        ),
        throwsA(isA<ArgumentError>()),
      );
    });
  });
}
