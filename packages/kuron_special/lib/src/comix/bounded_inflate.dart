import 'dart:io';
import 'dart:typed_data';

/// Chunked raw-DEFLATE inflate helper with a strict output byte ceiling to
/// guard against zip-bomb payloads in compressed API responses.
class BoundedInflate {
  const BoundedInflate._();

  static const int defaultMaxOutputBytes = 16 * 1024 * 1024; // 16 MiB

  /// Inflates raw DEFLATE [input], aborting with [FormatException] as soon as
  /// output would exceed [maxOutputBytes].
  static Uint8List inflateRawBounded(
    Uint8List input, {
    int maxOutputBytes = defaultMaxOutputBytes,
  }) {
    if (maxOutputBytes < 0 || maxOutputBytes > defaultMaxOutputBytes) {
      throw ArgumentError.value(
        maxOutputBytes,
        'maxOutputBytes',
        'must be between 0 and $defaultMaxOutputBytes',
      );
    }
    if (input.isEmpty) {
      throw const FormatException('Empty raw DEFLATE payload');
    }

    final sink = _BoundedByteSink(maxOutputBytes);
    try {
      final converter = ZLibCodec(raw: true).decoder
          .startChunkedConversion(sink);
      converter.add(input);
      converter.close();
      return sink.takeBytes();
    } on FormatException {
      rethrow;
    } on FileSystemException catch (e) {
      throw FormatException('Invalid raw DEFLATE payload: ${e.message}');
    } on OSError catch (e) {
      throw FormatException('Invalid raw DEFLATE payload: ${e.message}');
    } catch (e) {
      throw FormatException('Invalid raw DEFLATE payload: $e');
    }
  }
}

class _BoundedByteSink implements Sink<List<int>> {
  _BoundedByteSink(this._maxOutputBytes);

  final int _maxOutputBytes;
  final BytesBuilder _builder = BytesBuilder(copy: false);
  int _totalBytes = 0;

  @override
  void add(List<int> data) {
    if (_totalBytes + data.length > _maxOutputBytes) {
      throw FormatException(
        'Decompressed payload exceeds $_maxOutputBytes bytes',
      );
    }
    _totalBytes += data.length;
    _builder.add(data);
  }

  @override
  void close() {}

  Uint8List takeBytes() => _builder.takeBytes();
}
