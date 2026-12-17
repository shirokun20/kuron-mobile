import 'package:kuron_generic/src/readers/iwara_relay.dart';
import 'package:test/test.dart';

void main() {
  group('IwaraRelay.isViewUrl', () {
    test('accepts signed iwara view URLs on any cdn host', () {
      expect(
        IwaraRelay.isViewUrl(
          'https://acheron.iwara.tv/view?filename=a_360.mp4&expires=1',
        ),
        isTrue,
      );
      expect(IwaraRelay.isViewUrl('https://mikoto.iwara.tv/view?x=1'), isTrue);
      expect(IwaraRelay.isViewUrl('https://www.iwara.tv/view?v=1'), isTrue);
    });

    test('rejects non-view and non-iwara URLs', () {
      expect(
        IwaraRelay.isViewUrl('https://acheron.iwara.tv/download?x=1'),
        isFalse,
      );
      expect(IwaraRelay.isViewUrl('https://example.com/view?x=1'), isFalse);
      expect(IwaraRelay.isViewUrl('https://eviliwara.tv/view?x=1'), isFalse);
      expect(IwaraRelay.isViewUrl('not a url'), isFalse);
    });
  });

  group('IwaraRelay.normalizeTemplate', () {
    test('keeps a full template untouched', () {
      expect(
        IwaraRelay.normalizeTemplate('https://ss.ixq.pp.ua/view?url={url}'),
        'https://ss.ixq.pp.ua/view?url={url}',
      );
    });

    test('expands a bare base URL so pasting just the domain works', () {
      expect(
        IwaraRelay.normalizeTemplate('https://ss.ixq.pp.ua'),
        'https://ss.ixq.pp.ua/view?url={url}',
      );
      expect(
        IwaraRelay.normalizeTemplate('https://relay.example/worker/'),
        'https://relay.example/worker/view?url={url}',
      );
    });

    test('returns null for blank input', () {
      expect(IwaraRelay.normalizeTemplate(null), isNull);
      expect(IwaraRelay.normalizeTemplate('  '), isNull);
    });
  });

  group('IwaraRelay.wrap', () {
    const view =
        'https://acheron.iwara.tv/view?filename=a_360.mp4&expires=1796831517';
    const template = 'https://ss.ixq.pp.ua/view?url={url}';

    test('wraps an iwara view URL', () {
      final wrapped = IwaraRelay.wrap(view, template);
      expect(
        wrapped,
        'https://ss.ixq.pp.ua/view?url=${Uri.encodeComponent(view)}',
      );
    });

    test('accepts a bare base URL template', () {
      expect(
        IwaraRelay.wrap(view, 'https://ss.ixq.pp.ua'),
        'https://ss.ixq.pp.ua/view?url=${Uri.encodeComponent(view)}',
      );
    });

    test('leaves non-iwara URLs untouched', () {
      const mp4 = 'https://cdn.example.com/clip.mp4';
      expect(IwaraRelay.wrap(mp4, template), mp4);
    });

    test('never double-wraps an already relayed URL', () {
      final once = IwaraRelay.wrap(view, template);
      expect(IwaraRelay.wrap(once, template), once);
    });
  });

  group('IwaraRelay.directUrlOf', () {
    test('unwraps the inner iwara view URL', () {
      const view = 'https://acheron.iwara.tv/view?filename=a_360.mp4&expires=1';
      final relayed =
          'https://ss.ixq.pp.ua/view?url=${Uri.encodeComponent(view)}';
      expect(IwaraRelay.directUrlOf(relayed), view);
    });

    test('returns null without a url param or for non-iwara inner URLs', () {
      expect(IwaraRelay.directUrlOf('https://ss.ixq.pp.ua/view?x=1'), isNull);
      expect(
        IwaraRelay.directUrlOf(
          'https://ss.ixq.pp.ua/view?url=${Uri.encodeComponent('https://cdn.example.com/clip.mp4')}',
        ),
        isNull,
      );
    });
  });
}
