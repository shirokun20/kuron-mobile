// Dart reference tests for OpenSpec `native-source-engine` task 1.1.
//
// Proposed enrollment: `nicomanga@1.3.5:home` (see
// `support/native_source_engine_home_contract.dart`). Fixtures are
// self-contained synthetics mirroring the installed nicomanga revision
// 1.3.5 grid markup (`test/fixtures/nicomanga_grid_list.html`); no live
// fetch. These tests pin the normalized output the Kotlin engine must
// reproduce: item ids/titles/covers in order, source id, and pagination.
//
// Run: `fvm flutter test packages/kuron_generic/test/adapters/native_source_engine_home_contract_test.dart`
library;

import 'package:dio/dio.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/src/adapters/generic_scraper_adapter.dart';
import 'package:kuron_generic/src/parsers/generic_html_parser.dart';
import 'package:kuron_generic/src/url_builder/generic_url_builder.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

import '../support/native_source_engine_home_contract.dart';

GenericScraperAdapter _buildAdapter(Dio dio) => GenericScraperAdapter(
  dio: dio,
  urlBuilder: const GenericUrlBuilder(baseUrl: 'https://nicomanga.com'),
  parser: GenericHtmlParser(logger: Logger()),
  logger: Logger(),
  sourceId: kNseSourceId,
);

void main() {
  group('native-source-engine Home contract ($kNseHomeEnrollmentKey)', () {
    late Dio dio;
    late DioAdapter dioAdapter;
    late GenericScraperAdapter adapter;
    late Map<String, dynamic> config;

    setUp(() {
      dio = Dio(BaseOptions(baseUrl: 'https://nicomanga.com'));
      dioAdapter = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      adapter = _buildAdapter(dio);
      config = Map<String, dynamic>.from(kNseHomeConfig);
    });

    test(
      'first page: ordered cards with normalized ids/titles/covers',
      () async {
        dioAdapter.onGet(
          kNseHomeP1Url,
          (s) => s.reply(
            200,
            readNseFixture(kNseHomeP1Fixture),
            headers: {
              Headers.contentTypeHeader: ['text/html; charset=utf-8'],
            },
          ),
        );

        final result = await adapter.search(
          const SearchFilter(page: 1),
          config,
        );

        expect(result.items, hasLength(3));
        expect(result.items.map((e) => e.id).toList(), [
          'https://nicomanga.com/manga6770/395a262c.html',
          'https://nicomanga.com/manga7008/9483f2aa.html',
          'https://nicomanga.com/manga6239/391bd06b.html',
        ]);
        // cleanText + trim: source pads the first title with whitespace.
        expect(
          result.items.first.title,
          'ORE WA GAKUEN ZUNOU BATTLE NO ENSYUTSUKA! RAW',
        );
        expect(
          result.items[1].title,
          'HANGYAKUSHA TO SHITE OUKOKU DE SHOKEI SARETA KAKURE SAIKYU KISHI',
        );
        // Absolute covers pass through untouched.
        expect(
          result.items.first.coverUrl,
          'https://s4.ihlv1.xyz/images4/20260109/image_6960b7efe052a.jpg?imgmax=200',
        );
        // Relative covers absolutize against the source baseUrl.
        expect(
          result.items[1].coverUrl,
          'https://nicomanga.com/uploads/no-cover.jpg',
        );
        // Every card carries the enrolled source id.
        expect(result.items.map((e) => e.sourceId).toSet(), {kNseSourceId});
        expect(result.hasNextPage, isTrue);
      },
    );

    test(
      'next page: new ids in order, continuation stays on the same set',
      () async {
        dioAdapter.onGet(
          kNseHomeP1Url,
          (s) => s.reply(
            200,
            readNseFixture(kNseHomeP1Fixture),
            headers: {
              Headers.contentTypeHeader: ['text/html; charset=utf-8'],
            },
          ),
        );
        dioAdapter.onGet(
          kNseHomeP2Url,
          (s) => s.reply(
            200,
            readNseFixture(kNseHomeP2Fixture),
            headers: {
              Headers.contentTypeHeader: ['text/html; charset=utf-8'],
            },
          ),
        );

        final first = await adapter.search(const SearchFilter(page: 1), config);
        final second = await adapter.search(
          const SearchFilter(page: 2),
          config,
        );

        expect(second.items, hasLength(2));
        expect(second.items.map((e) => e.id).toList(), [
          'https://nicomanga.com/manga7010/aa11bb22.html',
          'https://nicomanga.com/manga7011/cc33dd44.html',
        ]);
        // No repeated page: page 2 shares no ids with page 1.
        final firstIds = first.items.map((e) => e.id).toSet();
        final secondIds = second.items.map((e) => e.id).toSet();
        expect(secondIds.intersection(firstIds), isEmpty);
        expect(second.hasNextPage, isTrue);
        expect(second.items.map((e) => e.sourceId).toSet(), {kNseSourceId});
      },
    );

    test('lazy covers resolve to data-src, not the 1px placeholder', () async {
      dioAdapter.onGet(
        kNseHomeP1Url,
        (s) => s.reply(
          200,
          readNseFixture(kNseHomeP1Fixture),
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        ),
      );

      final result = await adapter.search(const SearchFilter(page: 1), config);

      // Card 3 is lazy: `src` is a 1px gif, the real cover lives in
      // `data-src`. Extraction prefers the lazy attribute, so no
      // placeholder leaks into normalized output. The Kotlin engine must
      // reproduce this preference (`loading=lazy` + `data-src`).
      expect(
        result.items[2].coverUrl,
        'https://s4.ihlv1.xyz/images4/20260219/lazy-item_69971a9508fe4.jpg?imgmax=200',
      );
    });

    test(
      'valid empty: container present with zero cards is ok + hasNext false',
      () async {
        dioAdapter.onGet(
          kNseHomeP1Url,
          (s) => s.reply(
            200,
            readNseFixture(kNseHomeEmptyFixture),
            headers: {
              Headers.contentTypeHeader: ['text/html; charset=utf-8'],
            },
          ),
        );

        final result = await adapter.search(
          const SearchFilter(page: 1),
          config,
        );

        expect(result.items, isEmpty);
        expect(result.hasNextPage, isFalse);
      },
    );

    test('markup mismatch: contracted container absent collapses to empty '
        '(native spec wants parseFailure)', () async {
      dioAdapter.onGet(
        kNseHomeP1Url,
        (s) => s.reply(
          200,
          readNseFixture(kNseHomeMismatchFixture),
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        ),
      );

      final result = await adapter.search(const SearchFilter(page: 1), config);

      // Baseline Dart behavior: container miss yields zero items, but the
      // pagination `next` link is still present so hasNext stays true —
      // an (empty, hasNext=true) pair no genuine page can produce
      // (valid empty reports hasNext=false). Per `native-source-engine`
      // spec ("Invalid upstream markup" -> parseFailure), the Kotlin
      // engine must report a typed parse failure here instead of usable
      // data. Recorded parity gap: Dart signals it only implicitly.
      expect(result.items, isEmpty);
      expect(result.hasNextPage, isTrue);
    });

    test('pagination totals: catalog head reports last-page count', () async {
      dioAdapter.onGet(
        kNseHomeP1Url,
        (s) => s.reply(
          200,
          readNseFixture(kNseHomeP1Fixture),
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        ),
      );

      final result = await adapter.search(const SearchFilter(page: 1), config);

      expect(result.totalPages, 274);
    });
  });
}
