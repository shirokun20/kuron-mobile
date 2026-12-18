import 'package:flutter_test/flutter_test.dart';
import 'package:nhasixapp/data/datasources/remote/api/nhentai_api_models.dart';
import 'package:nhasixapp/data/datasources/remote/api/nhentai_image_url_builder.dart';

List<NhentaiImageInfo> _pages(int count, [String type = 'j']) =>
    List<NhentaiImageInfo>.generate(count, (_) => NhentaiImageInfo(type: type));

void main() {
  group('NhentaiImageUrlBuilder mirror rotation', () {
    test('spreads consecutive pages across distinct mirror hosts', () {
      final urls = NhentaiImageUrlBuilder.buildAllPageUrls(
        '12345',
        _pages(NhentaiImageUrlBuilder.imageServers.length),
      );

      final hosts = urls.map((u) => Uri.parse(u).host).toSet();
      expect(hosts.length, NhentaiImageUrlBuilder.imageServers.length);
    });

    test('rotation is deterministic per page number', () {
      final first = NhentaiImageUrlBuilder.buildAllPageUrls('12345', _pages(6));
      final second = NhentaiImageUrlBuilder.buildAllPageUrls(
        '12345',
        _pages(6),
      );
      expect(second, first);
    });

    test('serverIndexForPage maps 1-indexed pages round-robin', () {
      final n = NhentaiImageUrlBuilder.imageServers.length;
      for (var page = 1; page <= n * 2; page++) {
        expect(NhentaiImageUrlBuilder.serverIndexForPage(page), (page - 1) % n);
      }
    });

    test('explicit serverIndex acts as rotation offset', () {
      final urls = NhentaiImageUrlBuilder.buildAllPageUrls(
        '12345',
        _pages(3),
        serverIndex: 1,
      );
      expect(urls.first, startsWith(NhentaiImageUrlBuilder.imageServers[1]));
    });
  });

  group('NhentaiImageUrlBuilder failover', () {
    test('tryNextServer advances to the next mirror', () {
      final servers = NhentaiImageUrlBuilder.imageServers;
      final current = '${servers[0]}/12345/1.jpg';
      expect(
        NhentaiImageUrlBuilder.tryNextServer(current),
        '${servers[1]}/12345/1.jpg',
      );
    });

    test(
      'tryNextServer wraps past the last mirror, null for foreign hosts',
      () {
        final servers = NhentaiImageUrlBuilder.imageServers;
        expect(
          NhentaiImageUrlBuilder.tryNextServer('${servers.last}/12345/1.jpg'),
          '${servers.first}/12345/1.jpg',
        );
        expect(
          NhentaiImageUrlBuilder.tryNextServer(
            'https://cdn.example.com/12345/1.jpg',
          ),
          isNull,
        );
      },
    );

    test('failoverUrls lists every remaining mirror exactly once', () {
      final servers = NhentaiImageUrlBuilder.imageServers;
      final current = '${servers[0]}/12345/7.jpg';

      final failovers = NhentaiImageUrlBuilder.failoverUrls(current);

      expect(failovers, hasLength(servers.length - 1));
      // Order: next mirrors first, wrapping past the end.
      expect(failovers.first, '${servers[1]}/12345/7.jpg');
      expect(failovers.last, '${servers.last}/12345/7.jpg');
      // Current host never reappears: no retry loop back to a tried host.
      for (final url in failovers) {
        expect(url.startsWith(servers[0]), isFalse);
      }
    });

    test('failoverUrls from the last mirror wraps to the first', () {
      final servers = NhentaiImageUrlBuilder.imageServers;
      final current = '${servers.last}/12345/7.jpg';

      final failovers = NhentaiImageUrlBuilder.failoverUrls(current);

      expect(failovers, hasLength(servers.length - 1));
      expect(failovers.first, '${servers.first}/12345/7.jpg');
    });

    test('failoverUrls is empty for foreign hosts (bounded)', () {
      expect(
        NhentaiImageUrlBuilder.failoverUrls(
          'https://cdn.example.com/12345/1.jpg',
        ),
        isEmpty,
      );
    });

    test('origin-anchored walk visits every mirror once then stops', () {
      // This is the walk the reader performs: anchor on the primary,
      // consume failoverUrls once, never re-query mid-chain.
      final servers = NhentaiImageUrlBuilder.imageServers;
      for (final server in servers) {
        final origin = '$server/12345/1.jpg';
        final chain = <String>[
          origin,
          ...NhentaiImageUrlBuilder.failoverUrls(origin),
        ];
        expect(chain, hasLength(servers.length));
        expect(chain.toSet(), hasLength(servers.length));
        // Every server hosts the same path: same bytes, any host.
        for (final url in chain) {
          expect(url, endsWith('/12345/1.jpg'));
        }
      }
    });
  });
}
