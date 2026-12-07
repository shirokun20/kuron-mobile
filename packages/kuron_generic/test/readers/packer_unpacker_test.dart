import 'package:kuron_generic/src/readers/packer_unpacker.dart';
import 'package:test/test.dart';

/// Builds a Dean Edwards P.A.C.K.E.R. wrapper without executing any JS.
String packScript(String payload, List<String> words, int radix) {
  String escape(String s) => s.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
  return r"eval(function(p,a,c,k,e,d){e=function(c){return c.toString(a)};while(c--){if(k[c]){p=p.replace(new RegExp('\\b'+c.toString(a)+'\\b','g'),k[c])}}return p}("
      "'${escape(payload)}',$radix,${words.length},'${escape(words.join('|'))}'.split('|'),0,{}))";
}

void main() {
  group('PackerUnpacker', () {
    test('statically unpacks radix-36 payload into a master.m3u8 URL', () {
      final words = [
        'var',
        'https',
        'cdn',
        'example',
        'hls',
        'window',
        'path',
        'master.m3u8',
      ];
      final packed = packScript(r'5 4="1://2.3/6/7";', words, 36);

      final unpacked = PackerUnpacker.unpack(packed);

      expect(unpacked, 'window hls="https://cdn.example/path/master.m3u8";');
      expect(unpacked, contains('master.m3u8'));
    });

    test('statically unpacks radix-62 payload with upper-case tokens', () {
      final words = List<String>.generate(62, (i) => 'w$i');
      words[11] = 'https';
      words[36] = 'hls';
      words[60] = 'master.m3u8';
      final packed = packScript(r'A="b://Y";', words, 62);

      expect(PackerUnpacker.unpack(packed), 'hls="https://master.m3u8";');
    });

    test('substitutes only whole words with word boundaries', () {
      final words = List<String>.generate(36, (i) => 'w$i');
      words[1] = 'https';
      words[33] = 'var';
      // `x1` is one base-36 number (1189), out of range, so it must survive;
      // only the standalone `1` becomes `https`.
      final packed = packScript(r'x1=1;zz=2;', words, 36);

      final unpacked = PackerUnpacker.unpack(packed);

      expect(unpacked, contains('x1=https;'));
      expect(unpacked, isNot(contains('var=https')));
      expect(unpacked, contains('zz=w2;'));
    });

    test('keeps injected words literal and never executes JavaScript', () {
      final packed = packScript(r'1(2)', ['noop', 'alert', 'boom'], 36);

      expect(PackerUnpacker.unpack(packed), 'alert(boom)');
    });

    test('returns null for scripts without a P.A.C.K.E.R. block', () {
      expect(PackerUnpacker.unpack('<script>var a = 1;</script>'), isNull);
      expect(PackerUnpacker.unpackAll('nothing packed'), isEmpty);
    });
  });
}
