// Unit/adapter tests for config-driven `chapters.inlineRegex` extraction.
//
// Run with:
//   fvm flutter test packages/kuron_generic/test/adapters/inline_regex_chapters_test.dart
library;

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:kuron_generic/src/adapters/generic_scraper_adapter.dart';
import 'package:kuron_generic/src/parsers/generic_html_parser.dart';
import 'package:kuron_generic/src/url_builder/generic_url_builder.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

const _baseUrl = 'https://stream.test';
const _contentId = 'watashi-no-shiawase-na-kekkon-sub-indo';

const _defaultPattern =
    r'([a-zA-Z0-9%._-]+)/streaming/(\d+)/(720p|480p|360p)/([a-fA-F0-9]+)';

Map<String, dynamic> _config({
  Map<String, dynamic>? inlineRegex,
  String? container = 'ul.episode-list a',
  bool addCurrentPageAsChapter = false,
  String? defaultTitle,
  String? mode,
  String? jsonUrl,
  String? itemsPath,
  Map<String, dynamic>? jsonFields,
}) => {
  'source': 'teststream',
  'baseUrl': _baseUrl,
  'scraper': {
    'urlPatterns': {'detail': '/{id}/', 'chapter': '/{id}'},
    'selectors': {
      'detail': {
        'fields': {
          'title': {'selector': 'h1'},
        },
        'chapters': {
          'mode': ?mode,
          'url': ?jsonUrl,
          'itemsPath': ?itemsPath,
          'container': ?container,
          if (jsonFields != null)
            'fields': jsonFields
          else if (container != null)
            'fields': {
              'id': {'selector': 'self', 'attribute': 'href'},
              'title': {'selector': 'self', 'attribute': 'data-title'},
              'url': {'selector': 'self', 'attribute': 'href'},
            },
          'addCurrentPageAsChapter': addCurrentPageAsChapter,
          'defaultTitle': ?defaultTitle,
          'inlineRegex': ?inlineRegex,
        },
      },
    },
  },
};

String _buildNimegamiLikeRscHtml({
  required String slug,
  int episodes = 12,
  List<String> qualities = const ['360p', '480p', '720p'],
  bool includeHashAnchors = true,
  String? extraScript,
}) {
  final anchors = includeHashAnchors
      ? List.generate(
          episodes,
          (i) =>
              '<li><a href="#episode_${i + 1}" data-title="Episode ${i + 1}">Episode ${i + 1}</a></li>',
        ).join('\n')
      : '';
  // Emit episodes intentionally out of order (12..1) and qualities worst->best
  // to verify both numeric sorting and preferred-quality ranking.
  final rscEntries = <String>[];
  for (var ep = episodes; ep >= 1; ep--) {
    for (final q in qualities) {
      final hexToken =
          '${ep.toString().padLeft(2, '0')}${q == '720p'
              ? 'aa'
              : q == '480p'
              ? 'bb'
              : 'cc'}deadbeef';
      rscEntries.add('"$slug/streaming/$ep/$q/$hexToken"');
    }
  }
  return '''
<html><body>
<h1>Sample Series</h1>
<ul class="episode-list">$anchors</ul>
<script>self.__next_f.push([1,"${rscEntries.join(',').replaceAll('"', r'\"')}"])</script>
${extraScript ?? ''}
</body></html>
''';
}

void main() {
  late Dio dio;
  late DioAdapter dioAdapter;

  setUp(() {
    dio = Dio(BaseOptions(baseUrl: _baseUrl));
    dioAdapter = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
  });

  GenericScraperAdapter buildAdapter() => GenericScraperAdapter(
    dio: dio,
    parser: GenericHtmlParser(logger: Logger(level: Level.off)),
    urlBuilder: const GenericUrlBuilder(baseUrl: _baseUrl),
    logger: Logger(level: Level.off),
    sourceId: 'teststream',
  );

  void stubHtml(String path, String html) {
    dioAdapter.onGet(
      '$_baseUrl$path',
      (server) => server.reply(
        200,
        html,
        headers: {
          Headers.contentTypeHeader: ['text/html; charset=utf-8'],
        },
      ),
    );
  }

  group('fetchDetail() — chapters.inlineRegex', () {
    test('extracts 12 ordered chapters picking 720p from 36 RSC paths over hash-only DOM anchors', () async {
      final html = _buildNimegamiLikeRscHtml(slug: _contentId);
      stubHtml('/$_contentId/', html);

      final adapter = buildAdapter();
      final detail = await adapter.fetchDetail(
        _contentId,
        _config(
          // Actual fixture anchor container yielding hash-only #episode_1..12.
          container: 'ul.episode-list a',
          addCurrentPageAsChapter: true,
          defaultTitle: 'Watch',
          inlineRegex: {
            'pattern': _defaultPattern,
            'id': '{1}/streaming/{2}/{3}/{4}',
            'title': 'Episode {2}',
            'url': '/{1}/streaming/{2}/{3}/{4}',
            'dedupeKey': '{2}',
            'preferValue': '{3}',
            'preferOrder': ['720p', '480p', '360p'],
            'sortKey': '{2}',
            'sortOrder': 'asc',
          },
        ),
      );
      final chapters = detail.content.chapters ?? [];

      expect(chapters, hasLength(12));
      for (var i = 0; i < 12; i++) {
        final ep = i + 1;
        final token = '${ep.toString().padLeft(2, '0')}aadeadbeef';
        expect(chapters[i].id, '$_contentId/streaming/$ep/720p/$token');
        expect(chapters[i].title, 'Episode $ep');
        expect(
          chapters[i].url,
          '$_baseUrl/$_contentId/streaming/$ep/720p/$token',
        );
      }
    });

    test('falls back to next preferred quality and uses dense ranks ignoring blanks', () async {
      final html =
          '''
<html><body>
<h1>Fallback Test</h1>
<script>
self.__next_f.push([1,"$_contentId/streaming/1/360p/11cc00,$_contentId/streaming/1/480p/11bb00,$_contentId/streaming/2/360p/22cc00,$_contentId/streaming/3/720p/33aa00,$_contentId/streaming/3/480p/33bb00"]);
</script>
</body></html>
''';
      stubHtml('/$_contentId/', html);

      final adapter = buildAdapter();
      final detail = await adapter.fetchDetail(
        _contentId,
        _config(
          container: null,
          inlineRegex: {
            'pattern': _defaultPattern,
            'id': '{1}/streaming/{2}/{3}/{4}',
            'title': 'Episode {2}',
            'url': '/{1}/streaming/{2}/{3}/{4}',
            'dedupeKey': '{2}',
            'preferValue': '{3}',
            // Blank entry must NOT shift 480p into the unranked sentinel.
            'preferOrder': ['', '720p', '480p'],
            'sortKey': '{2}',
            'sortOrder': 'asc',
          },
        ),
      );
      final chapters = detail.content.chapters ?? [];

      expect(chapters, hasLength(3));
      expect(chapters[0].id, '$_contentId/streaming/1/480p/11bb00');
      expect(chapters[1].id, '$_contentId/streaming/2/360p/22cc00');
      expect(chapters[2].id, '$_contentId/streaming/3/720p/33aa00');
    });

    test('supports named capture groups and descending numeric sort', () async {
      final html =
          '''
<html><body>
<h1>Named Groups</h1>
<script>
"$_contentId/streaming/2/720p/aaa2",
"$_contentId/streaming/10/720p/aaa10",
"$_contentId/streaming/1/720p/aaa1"
</script>
</body></html>
''';
      stubHtml('/$_contentId/', html);

      final adapter = buildAdapter();
      final detail = await adapter.fetchDetail(
        _contentId,
        _config(
          container: null,
          inlineRegex: {
            'pattern': r'(?<slug>[a-zA-Z0-9%._-]+)/streaming/(?<ep>\d+)/(?<q>720p|480p|360p)/(?<tok>[a-fA-F0-9]+)',
            'id': '{slug}/streaming/{ep}/{q}/{tok}',
            'title': 'Ep {ep} ({q})',
            'url': '/{slug}/streaming/{ep}/{q}/{tok}',
            'dedupeKey': '{ep}',
            'preferValue': '{q}',
            'preferOrder': ['720p', '480p', '360p'],
            'sortKey': '{ep}',
            'sortOrder': 'desc',
          },
        ),
      );
      final chapters = detail.content.chapters ?? [];

      expect(chapters.map((c) => c.title).toList(), [
        'Ep 10 (720p)',
        'Ep 2 (720p)',
        'Ep 1 (720p)',
      ]);
    });

    test('uses total ordering for mixed numeric and text sort keys', () async {
      const html = '''
<html><body>
<h1>Mixed Sort</h1>
<script>
"show/s/NaN/720p/a1",
"show/s/10/720p/a2",
"show/s/ova/720p/a3",
"show/s/2/720p/a4",
"show/s/Infinity/720p/a5"
</script>
</body></html>
''';
      stubHtml('/show/', html);

      final adapter = buildAdapter();
      final detail = await adapter.fetchDetail(
        'show',
        _config(
          container: null,
          inlineRegex: {
            'pattern': r'(show)/s/([^/]+)/(720p)/([a-f0-9]+)',
            'id': '{1}/s/{2}/{3}/{4}',
            'title': 'Ep {2}',
            'url': '/{1}/s/{2}/{3}/{4}',
            'dedupeKey': '{2}',
            'sortKey': '{2}',
            'sortOrder': 'asc',
          },
        ),
      );
      final titles = (detail.content.chapters ?? []).map((c) => c.title);

      // Finite numbers come first in numeric order, then non-numeric text
      // keys (including NaN/Infinity strings) lexicographically.
      expect(titles.toList(), [
        'Ep 2',
        'Ep 10',
        'Ep Infinity',
        'Ep NaN',
        'Ep ova',
      ]);
    });

    test('deduplicates equal-rank matches deterministically and enforces maxMatches independently of maxChapters', () async {
      final html =
          '''
<html><body>
<h1>Dup and Caps</h1>
<script>
"$_contentId/streaming/1/720p/111111",
"$_contentId/streaming/1/720p/222222",
"$_contentId/streaming/2/720p/333333",
"$_contentId/streaming/3/720p/444444",
"$_contentId/streaming/4/720p/555555"
</script>
</body></html>
''';
      stubHtml('/$_contentId/', html);
      final adapter = buildAdapter();

      // maxMatches alone: stops after scanning 3 matches (ep 1 dup + ep 2).
      final matchCapped = await adapter.fetchDetail(
        _contentId,
        _config(
          container: null,
          inlineRegex: {
            'pattern': _defaultPattern,
            'id': '{1}/streaming/{2}/{3}/{4}',
            'title': 'Episode {2}',
            'url': '/{1}/streaming/{2}/{3}/{4}',
            'dedupeKey': '{2}',
            'preferValue': '{3}',
            'preferOrder': ['720p', '480p', '360p'],
            'sortKey': '{2}',
            'sortOrder': 'asc',
            'maxMatches': 3,
            'maxChapters': 100,
          },
        ),
      );
      expect((matchCapped.content.chapters ?? []).map((c) => c.id).toList(), [
        '$_contentId/streaming/1/720p/111111',
        '$_contentId/streaming/2/720p/333333',
      ]);

      // maxChapters alone: scans all matches, dedupes, sorts, then trims.
      final chapterCapped = await adapter.fetchDetail(
        _contentId,
        _config(
          container: null,
          inlineRegex: {
            'pattern': _defaultPattern,
            'id': '{1}/streaming/{2}/{3}/{4}',
            'title': 'Episode {2}',
            'url': '/{1}/streaming/{2}/{3}/{4}',
            'dedupeKey': '{2}',
            'preferValue': '{3}',
            'preferOrder': ['720p', '480p', '360p'],
            'sortKey': '{2}',
            'sortOrder': 'asc',
            'maxMatches': 100,
            'maxChapters': 2,
          },
        ),
      );
      expect((chapterCapped.content.chapters ?? []).map((c) => c.id).toList(), [
        '$_contentId/streaming/1/720p/111111',
        '$_contentId/streaming/2/720p/333333',
      ]);
    });

    test('dedupes final identity before maxChapters so collisions do not underfill', () async {
      const html = '''
<html><body>
<h1>Identity Dedupe</h1>
<script>
"k1:show/ep/1/aa",
"k2:show/ep/1/aa",
"k3:show/ep/2/bb"
</script>
</body></html>
''';
      stubHtml('/show/', html);

      final adapter = buildAdapter();
      final detail = await adapter.fetchDetail(
        'show',
        _config(
          container: null,
          inlineRegex: {
            'pattern': r'(k\d+):(show/ep/\d+/[a-f0-9]+)',
            'id': '{2}',
            'title': 'Ep {1}',
            'url': '/{2}',
            'dedupeKey': '{1}',
            'maxChapters': 2,
          },
        ),
      );
      final chapters = detail.content.chapters ?? [];

      expect(chapters, hasLength(2));
      expect(chapters.map((c) => c.id).toList(), [
        'show/ep/1/aa',
        'show/ep/2/bb',
      ]);
    });

    test('handles invalid regex, malformed dynamic config, non-finite caps, and zero-width matches safely', () async {
      const html =
          '''
<html><body>
<h1>Safety</h1>
<script>"$_contentId/streaming/1/720p/aa11"</script>
</body></html>
''';
      stubHtml('/$_contentId/', html);
      final adapter = buildAdapter();

      final invalidDetail = await adapter.fetchDetail(
        _contentId,
        _config(
          container: 'a[rel=chapter]',
          addCurrentPageAsChapter: true,
          defaultTitle: 'Watch',
          inlineRegex: {'pattern': '[unclosed-group'},
        ),
      );
      expect(invalidDetail.content.chapters, hasLength(1));
      expect(invalidDetail.content.chapters!.first.title, 'Watch');

      final malformedTypeDetail = await adapter.fetchDetail(
        _contentId,
        _config(
          container: null,
          addCurrentPageAsChapter: true,
          defaultTitle: 'Watch',
          inlineRegex: {'pattern': 123},
        ),
      );
      expect(malformedTypeDetail.content.chapters, hasLength(1));
      expect(malformedTypeDetail.content.chapters!.first.title, 'Watch');

      final nonFiniteCapDetail = await adapter.fetchDetail(
        _contentId,
        _config(
          container: null,
          inlineRegex: {
            'pattern': _defaultPattern,
            'id': '{1}/streaming/{2}/{3}/{4}',
            'title': 42,
            'url': '/{1}/streaming/{2}/{3}/{4}',
            'maxMatches': double.infinity,
            'maxChapters': double.nan,
          },
        ),
      );
      expect(nonFiniteCapDetail.content.chapters, hasLength(1));
      expect(
        nonFiniteCapDetail.content.chapters!.first.title,
        '$_contentId/streaming/1/720p/aa11',
      );

      final zeroWidthDetail = await adapter.fetchDetail(
        _contentId,
        _config(
          container: null,
          addCurrentPageAsChapter: true,
          defaultTitle: 'Watch',
          inlineRegex: {'pattern': r'z*', 'maxMatches': 10},
        ),
      );
      expect(zeroWidthDetail.content.chapters, hasLength(1));
      expect(zeroWidthDetail.content.chapters!.first.title, 'Watch');

      final redosDetail = await adapter.fetchDetail(
        _contentId,
        _config(
          container: null,
          addCurrentPageAsChapter: true,
          defaultTitle: 'Watch',
          inlineRegex: {'pattern': r'(a+)+$'},
        ),
      );
      expect(redosDetail.content.chapters, hasLength(1));
      expect(redosDetail.content.chapters!.first.title, 'Watch');

      final overLimitDetail = await adapter.fetchDetail(
        _contentId,
        _config(
          container: null,
          addCurrentPageAsChapter: true,
          defaultTitle: 'Watch',
          inlineRegex: {'pattern': _defaultPattern, 'maxHtmlLength': 10},
        ),
      );
      expect(overLimitDetail.content.chapters, hasLength(1));
      expect(overLimitDetail.content.chapters!.first.title, 'Watch');

      final authorityPlaceholderDetail = await adapter.fetchDetail(
        _contentId,
        _config(
          container: null,
          addCurrentPageAsChapter: true,
          defaultTitle: 'Watch',
          inlineRegex: {
            'pattern': _defaultPattern,
            'id': '{1}',
            'url': 'https://{1}/streaming/{2}',
          },
        ),
      );
      expect(authorityPlaceholderDetail.content.chapters, hasLength(1));
      expect(authorityPlaceholderDetail.content.chapters!.first.title, 'Watch');

      // Non-http(s) scheme template and scheme-placeholder template rejected.
      final nonHttpSchemeDetail = await adapter.fetchDetail(
        _contentId,
        _config(
          container: null,
          addCurrentPageAsChapter: true,
          defaultTitle: 'Watch',
          inlineRegex: {
            'pattern': _defaultPattern,
            'id': '{1}',
            'url': 'javascript://host/{1}',
          },
        ),
      );
      expect(nonHttpSchemeDetail.content.chapters, hasLength(1));
      expect(nonHttpSchemeDetail.content.chapters!.first.title, 'Watch');

      final schemePlaceholderDetail = await adapter.fetchDetail(
        _contentId,
        _config(
          container: null,
          addCurrentPageAsChapter: true,
          defaultTitle: 'Watch',
          inlineRegex: {
            'pattern': _defaultPattern,
            'id': '{1}',
            'url': '{1}://host/streaming/{2}',
          },
        ),
      );
      expect(schemePlaceholderDetail.content.chapters, hasLength(1));
      expect(schemePlaceholderDetail.content.chapters!.first.title, 'Watch');

      // Killable isolate enforces timeout on catastrophic backtracking that
      // bypasses the static nested-quantifier heuristic.
      stubHtml('/backtrack/', '${'a' * 35}!');
      final sw = Stopwatch()..start();
      final backtrackDetail = await adapter.fetchDetail(
        'backtrack',
        _config(
          container: null,
          addCurrentPageAsChapter: true,
          defaultTitle: 'Watch',
          inlineRegex: {'pattern': r'(a|aa)+$', 'timeoutMs': 100},
        ),
      );
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(2000));
      expect(backtrackDetail.content.chapters, hasLength(1));
      expect(backtrackDetail.content.chapters!.first.title, 'Watch');

      // Relative URL template with embedded `://` in query must still reject
      // `..` in the raw path before `?`.
      stubHtml('/embedded-scheme/', '<script>"tok1"</script>');
      final embeddedSchemeDetail = await adapter.fetchDetail(
        'embedded-scheme',
        _config(
          container: null,
          addCurrentPageAsChapter: true,
          defaultTitle: 'Watch',
          inlineRegex: {
            'pattern': r'(tok1)',
            'id': '{1}',
            'url': '/foo/../bar?next=https://evil.test/{1}',
          },
        ),
      );
      expect(embeddedSchemeDetail.content.chapters, hasLength(1));
      expect(embeddedSchemeDetail.content.chapters!.first.title, 'Watch');

      // Large unreferenced capture (600 KiB) must NOT trip the 512 KiB
      // aggregate output budget because only referenced captures are kept.
      final bigUnused = 'x' * (600 * 1024);
      stubHtml('/unused-capture/', '"tok1:$bigUnused"');
      final unusedCapDetail = await adapter.fetchDetail(
        'unused-capture',
        _config(
          container: null,
          inlineRegex: {
            'pattern': r'(tok1):([x]+)',
            'id': '{1}',
            'title': 'Episode {1}',
            'url': '/{1}',
          },
        ),
      );
      expect(unusedCapDetail.content.chapters, hasLength(1));
      expect(unusedCapDetail.content.chapters!.first.id, 'tok1');

      // Oversized REFERENCED capture (> 512 KiB) stops cleanly under budget.
      stubHtml('/big-referenced/', '"tok1:$bigUnused"');
      final bigRefDetail = await adapter.fetchDetail(
        'big-referenced',
        _config(
          container: null,
          addCurrentPageAsChapter: true,
          defaultTitle: 'Watch',
          inlineRegex: {
            'pattern': r'(tok1):([x]+)',
            'id': '{1}',
            'title': '{2}',
            'url': '/{1}',
          },
        ),
      );
      expect(bigRefDetail.content.chapters, hasLength(1));
      expect(bigRefDetail.content.chapters!.first.title, 'Watch');

      // Declared but unmatched optional named `(?<id>...)` must NOT silently
      // fall back to the parent contentId.
      stubHtml('/parent-content-id/', '"prefix:ep1"');
      final unmatchedIdDetail = await adapter.fetchDetail(
        'parent-content-id',
        _config(
          container: null,
          addCurrentPageAsChapter: true,
          defaultTitle: 'Watch',
          inlineRegex: {
            'pattern': r'prefix:(?<id>missing)?(?<ep>ep1)',
            'id': '{id}',
            'title': 'Episode {ep}',
            'url': '/{ep}',
          },
        ),
      );
      expect(unmatchedIdDetail.content.chapters, hasLength(1));
      expect(unmatchedIdDetail.content.chapters!.first.title, 'Watch');
    });

    test('preserves percent-encoded slugs and rejects traversal/encoded-forbidden/control/protocol-relative paths', () async {
      const encodedSlug = 'SK%E2%88%9E';
      const html = '''
<html><body>
<h1>Encoded</h1>
<script>
"SK%E2%88%9E/streaming/1/720p/aaaa",
"../streaming/2/720p/bbbb",
"bad\\slug/streaming/3/720p/cccc",
"evil?x=1#y/streaming/4/720p/dddd",
"/evil.example/streaming/5/720p/eeee",
"%2e%2e/streaming/6/720p/ffff",
"a%2fb/streaming/7/720p/1234",
"a%5cb/streaming/8/720p/5678"
</script>
</body></html>
''';
      stubHtml('/$encodedSlug/', html);

      final adapter = buildAdapter();
      final detail = await adapter.fetchDetail(
        encodedSlug,
        _config(
          container: null,
          inlineRegex: {
            'pattern': r'([^\s",]+)/streaming/(\d+)/(720p)/([a-fA-F0-9]+)',
            'id': '{1}/streaming/{2}/{3}/{4}',
            'title': 'Episode {2}',
            'url': '/{1}/streaming/{2}/{3}/{4}',
            'dedupeKey': '{2}',
            'sortKey': '{2}',
            'sortOrder': 'asc',
          },
        ),
      );
      final chapters = detail.content.chapters ?? [];

      expect(chapters.map((c) => c.title).toList(), ['Episode 1', 'Episode 4']);
      expect(chapters[0].id, '$encodedSlug/streaming/1/720p/aaaa');
      expect(chapters[0].url, '$_baseUrl/$encodedSlug/streaming/1/720p/aaaa');
      expect(chapters[0].url, isNot(contains('%25E2')));
      expect(chapters[1].url, contains('evil%3Fx%3D1%23y'));
      expect(Uri.parse(chapters[1].url).hasQuery, isFalse);
      expect(Uri.parse(chapters[1].url).hasFragment, isFalse);
    });

    test('keeps existing _extractInlineAllEpisodes compatibility and prefers single inlineRegex hit when matched', () async {
      const html = '''
<html><body>
<h1>Legacy Inline</h1>
<script>
const animeSlug = "legacy-show";
const allEpisodes = [
  {"episode_number": 1, "title": "First"},
  {"episode_number": 2.0, "title": ""}
];
</script>
</body></html>
''';
      stubHtml('/legacy-show/', html);
      final adapter = buildAdapter();

      // Case 1: no inlineRegex configured at all.
      final legacyDetail = await adapter.fetchDetail(
        'legacy-show',
        _config(container: 'a[rel=chapter]'),
      );
      final legacyChapters = legacyDetail.content.chapters ?? [];
      expect(legacyChapters, hasLength(2));
      expect(legacyChapters[0].id, 'legacy-show-episode-1');
      expect(legacyChapters[0].title, 'EP 1 - First');
      expect(legacyChapters[1].id, 'legacy-show-episode-2');
      expect(legacyChapters[1].title, 'Episode 2');

      // Case 2: inlineRegex configured but matches nothing -> still falls
      // back to _extractInlineAllEpisodes.
      final fallbackDetail = await adapter.fetchDetail(
        'legacy-show',
        _config(
          container: 'a[rel=chapter]',
          inlineRegex: {'pattern': r'no-such-path/(\d+)'},
        ),
      );
      expect(fallbackDetail.content.chapters, hasLength(2));
      expect(
        fallbackDetail.content.chapters!.first.id,
        'legacy-show-episode-1',
      );

      // Case 3: single valid inlineRegex match is NOT clobbered by allEpisodes.
      stubHtml('/single-match/', '''
<html><body>
<h1>Single</h1>
<script>
"single-match/streaming/1/720p/aa11";
const allEpisodes = [{"episode_number": 9, "title": "Wrong"}];
</script>
</body></html>
''');
      final singleDetail = await adapter.fetchDetail(
        'single-match',
        _config(
          container: 'a[rel=chapter]',
          inlineRegex: {
            'pattern': _defaultPattern,
            'id': '{1}/streaming/{2}/{3}/{4}',
            'title': 'Episode {2}',
            'url': '/{1}/streaming/{2}/{3}/{4}',
          },
        ),
      );
      expect(singleDetail.content.chapters, hasLength(1));
      expect(
        singleDetail.content.chapters!.first.id,
        'single-match/streaming/1/720p/aa11',
      );
    });

    test(
      'respects real DOM precedence and JSON mode success/fallback',
      () async {
        const realDomHtml =
            '''
<html><body>
<h1>DOM Wins</h1>
<ul class="episode-list">
  <li><a href="https://stream.test/ep-1" data-title="DOM Ep 1">DOM Ep 1</a></li>
  <li><a href="https://stream.test/ep-2" data-title="DOM Ep 2">DOM Ep 2</a></li>
</ul>
<script>"$_contentId/streaming/1/720p/aaaa"</script>
</body></html>
''';
        stubHtml('/dom-wins/', realDomHtml);
        final adapter = buildAdapter();

        final domDetail = await adapter.fetchDetail(
          'dom-wins',
          _config(
            container: 'ul.episode-list a',
            inlineRegex: {
              'pattern': _defaultPattern,
              'id': '{1}/streaming/{2}/{3}/{4}',
              'title': 'Regex Ep {2}',
              'url': '/{1}/streaming/{2}/{3}/{4}',
            },
          ),
        );
        expect(
          (domDetail.content.chapters ?? []).map((c) => c.title).toList(),
          ['DOM Ep 1', 'DOM Ep 2'],
        );

        // JSON mode success skips inlineRegex.
        stubHtml(
          '/json-ok/',
          '<script>"$_contentId/streaming/1/720p/aaaa"</script>',
        );
        dioAdapter.onGet(
          '$_baseUrl/api/chapters/json-ok',
          (server) => server.reply(
            200,
            jsonEncode({
              'items': [
                {'slug': 'ep-j1', 'title': 'JSON Ep 1'},
              ],
            }),
            headers: {
              Headers.contentTypeHeader: ['application/json; charset=utf-8'],
            },
          ),
        );
        final jsonOkDetail = await adapter.fetchDetail(
          'json-ok',
          _config(
            mode: 'json',
            jsonUrl: '/api/chapters/{id}',
            itemsPath: 'items',
            container: null,
            jsonFields: {
              'id': {'path': 'slug'},
              'title': {'path': 'title'},
              'url': {'path': 'slug', 'template': '/{slug}'},
            },
            inlineRegex: {
              'pattern': _defaultPattern,
              'id': '{1}/streaming/{2}/{3}/{4}',
              'title': 'Regex Ep {2}',
              'url': '/{1}/streaming/{2}/{3}/{4}',
            },
          ),
        );
        expect(
          (jsonOkDetail.content.chapters ?? []).map((c) => c.title).toList(),
          ['JSON Ep 1'],
        );

        // JSON mode failure falls back to inlineRegex.
        stubHtml(
          '/json-fail/',
          '<script>"$_contentId/streaming/1/720p/aaaa"</script>',
        );
        dioAdapter.onGet(
          '$_baseUrl/api/chapters/json-fail',
          (server) => server.reply(500, 'error'),
        );
        final jsonFailDetail = await adapter.fetchDetail(
          'json-fail',
          _config(
            mode: 'json',
            jsonUrl: '/api/chapters/{id}',
            itemsPath: 'items',
            container: null,
            jsonFields: {
              'id': {'path': 'slug'},
              'title': {'path': 'title'},
              'url': {'path': 'slug', 'template': '/{slug}'},
            },
            inlineRegex: {
              'pattern': _defaultPattern,
              'id': '{1}/streaming/{2}/{3}/{4}',
              'title': 'Regex Ep {2}',
              'url': '/{1}/streaming/{2}/{3}/{4}',
            },
          ),
        );
        expect(
          (jsonFailDetail.content.chapters ?? []).map((c) => c.title).toList(),
          ['Regex Ep 1'],
        );

        // DOM ID-only rows (empty url, valid non-# id) keep DOM precedence.
        stubHtml('/id-only-dom/', '''
<html><body>
<h1>ID-only DOM</h1>
<ul class="episode-list">
  <li><a data-id="ep-id-1" data-title="ID Ep 1">ID Ep 1</a></li>
  <li><a data-id="ep-id-2" data-title="ID Ep 2">ID Ep 2</a></li>
</ul>
<script>"$_contentId/streaming/1/720p/aaaa"</script>
</body></html>
''');
        final idOnlyDomDetail = await adapter.fetchDetail('id-only-dom', {
          'source': 'teststream',
          'baseUrl': _baseUrl,
          'scraper': {
            'urlPatterns': {'detail': '/{id}/', 'chapter': '/{id}'},
            'selectors': {
              'detail': {
                'fields': {
                  'title': {'selector': 'h1'},
                },
                'chapters': {
                  'container': 'ul.episode-list a',
                  'fields': {
                    'id': {'selector': 'self', 'attribute': 'data-id'},
                    'title': {'selector': 'self', 'attribute': 'data-title'},
                  },
                  'inlineRegex': {
                    'pattern': _defaultPattern,
                    'id': '{1}/streaming/{2}/{3}/{4}',
                    'title': 'Regex Ep {2}',
                    'url': '/{1}/streaming/{2}/{3}/{4}',
                  },
                },
              },
            },
          },
        });
        expect(
          (idOnlyDomDetail.content.chapters ?? []).map((c) => c.id).toList(),
          ['ep-id-1', 'ep-id-2'],
        );
      },
    );

    test('injects {pageId} into templates safely including percent-encoded slugs and rejects unsafe values', () async {
      const encodedSlug = 'SK%E2%88%9E';
      const html = '''
<html><body>
<h1>PageId Injection</h1>
<script>
self.__next_f.push([1,"{\\"ep\\":1,\\"q\\":\\"720p\\",\\"url\\":\\"\\\\/download\\\\/aa11bb\\\\/\\"}"])
</script>
</body></html>
''';
      stubHtml('/$encodedSlug/', html);
      final adapter = buildAdapter();

      final encodedDetail = await adapter.fetchDetail(
        encodedSlug,
        _config(
          container: null,
          inlineRegex: {
            'pattern': r'\\"ep\\":(\d+),\\"q\\":\\"(720p|480p|360p)\\",\\"url\\":\\"\\\\/download\\\\/([a-fA-F0-9]+)\\\\/\\"',
            'id': '{pageId}/streaming/{1}/{2}/{3}',
            'title': '{pageId} - Episode {1}',
            'url': '/{pageId}/streaming/{1}/{2}/{3}/',
            'dedupeKey': '{pageId}:{1}',
            'sortKey': '{1}',
            'sortOrder': 'asc',
          },
        ),
      );
      final chapters = encodedDetail.content.chapters ?? [];
      expect(chapters, hasLength(1));
      expect(chapters[0].id, '$encodedSlug/streaming/1/720p/aa11bb');
      expect(chapters[0].title, '$encodedSlug - Episode 1');
      expect(
        chapters[0].url,
        '$_baseUrl/$encodedSlug/streaming/1/720p/aa11bb/',
      );
      expect(chapters[0].url, isNot(contains('%25E2')));

      // Unsafe traversal / encoded-separator / leading-or-trailing raw
      // control contentId rejected for {pageId} in path templates.
      for (final unsafeSlug in [
        '../evil',
        'a%2fb',
        'safe-slug\n',
        '\tsafe-slug',
      ]) {
        stubHtml('/$unsafeSlug/', html);
        final detail = await adapter.fetchDetail(
          unsafeSlug,
          _config(
            container: null,
            addCurrentPageAsChapter: true,
            defaultTitle: 'Watch',
            inlineRegex: {
              'pattern': r'\\"ep\\":(\d+),\\"q\\":\\"(720p|480p|360p)\\",\\"url\\":\\"\\\\/download\\\\/([a-fA-F0-9]+)\\\\/\\"',
              'id': '{pageId}/streaming/{1}/{2}/{3}',
              'title': 'Episode {1}',
              'url': '/{pageId}/streaming/{1}/{2}/{3}/',
            },
          ),
        );
        expect(detail.content.chapters, hasLength(1));
        expect(detail.content.chapters!.first.title, 'Watch');
      }

      // Legacy Item #250 compatibility: a newline-padded capture in `{1}`
      // still trims and resolves while post-trim validation rejects embedded
      // control characters.
      stubHtml('/legacy-padded/', '<script>item:\nshow/ep/1/aa\n;</script>');
      final legacyPadded = await adapter.fetchDetail(
        'legacy-padded',
        _config(
          container: null,
          inlineRegex: {
            'pattern': r'item:(\s*show/ep/\d+/[a-f0-9]+\s*);',
            'id': '{1}',
            'title': 'Episode 1',
            'url': '/{1}',
          },
        ),
      );
      expect(legacyPadded.content.chapters, hasLength(1));
      expect(legacyPadded.content.chapters!.first.id, 'show/ep/1/aa');
      expect(
        legacyPadded.content.chapters!.first.url,
        '$_baseUrl/show/ep/1/aa',
      );

      // Declared optional named (?<pageId>...) that didn't match must NOT
      // silently fall back to parent contentId.
      stubHtml('/unmatched-page-id/', '"prefix:ep1"');
      final unmatchedPageId = await adapter.fetchDetail(
        'unmatched-page-id',
        _config(
          container: null,
          addCurrentPageAsChapter: true,
          defaultTitle: 'Watch',
          inlineRegex: {
            'pattern': r'prefix:(?<pageId>missing)?(?<ep>ep1)',
            'id': '{pageId}/{ep}',
            'title': 'Episode {ep}',
            'url': '/{pageId}/{ep}',
          },
        ),
      );
      expect(unmatchedPageId.content.chapters, hasLength(1));
      expect(unmatchedPageId.content.chapters!.first.title, 'Watch');
    });

    test('merges fallbackPatterns after primary so primary wins Episode 1 and fallback fills 2..12 sorted with 720p preference', () async {
      const slug = 'fuufu-ijou-koibito-miman-sub-indo';
      // Primary only exposes Episode 1 (480p literal /streaming/ URL).
      // Escaped RSC JSON objects expose Episodes 1..12 without the slug,
      // emitted out of order (12..1) and worst->best quality.
      final rscObjects = <String>[];
      for (var ep = 12; ep >= 1; ep--) {
        for (final q in ['360p', '480p', '720p']) {
          final tok =
              '${ep.toString().padLeft(2, '0')}${q == '720p'
                  ? 'aa'
                  : q == '480p'
                  ? 'bb'
                  : 'cc'}feed';
          rscObjects.add(
            '{"ep":$ep,"q":"$q","url":"\\\\/download\\\\/$tok\\\\/"}',
          );
        }
      }
      final escapedRsc = rscObjects.join(',').replaceAll('"', r'\"');
      final html =
          '''
<html><body>
<h1>Fuufu Ijou</h1>
<a href="/$slug/streaming/1/480p/01bbcafe">Episode 1</a>
<script>self.__next_f.push([1,"$escapedRsc"])</script>
</body></html>
''';
      stubHtml('/$slug/', html);

      final adapter = buildAdapter();
      final detail = await adapter.fetchDetail(
        slug,
        _config(
          container: null,
          inlineRegex: {
            'pattern': _defaultPattern,
            'id': '{1}/streaming/{2}/{3}/{4}',
            'title': 'Episode {2}',
            'url': '/{1}/streaming/{2}/{3}/{4}/',
            'dedupeKey': '{2}',
            'preferValue': '{3}',
            'preferOrder': ['720p', '480p', '360p'],
            'sortKey': '{2}',
            'sortOrder': 'asc',
            'fallbackPatterns': [
              {
                'pattern': r'\\"ep\\":(\d+),\\"q\\":\\"(720p|480p|360p)\\",\\"url\\":\\"\\\\/download\\\\/([a-fA-F0-9]+)\\\\/\\"',
                'id': '{pageId}/streaming/{1}/{2}/{3}',
                'title': 'Episode {1}',
                'url': '/{pageId}/streaming/{1}/{2}/{3}/',
                'dedupeKey': '{1}',
                'preferValue': '{2}',
                'sortKey': '{1}',
              },
            ],
          },
        ),
      );
      final chapters = detail.content.chapters ?? [];

      expect(chapters, hasLength(12));
      // Episode 1 MUST keep the primary match (480p 01bbcafe), NOT the
      // fallback's 720p match.
      expect(chapters[0].id, '$slug/streaming/1/480p/01bbcafe');
      expect(chapters[0].title, 'Episode 1');
      expect(chapters[0].url, '$_baseUrl/$slug/streaming/1/480p/01bbcafe/');
      // Episodes 2..12 come from fallback with 720p preference, sorted asc.
      for (var ep = 2; ep <= 12; ep++) {
        final tok = '${ep.toString().padLeft(2, '0')}aafeed';
        expect(chapters[ep - 1].id, '$slug/streaming/$ep/720p/$tok');
        expect(chapters[ep - 1].title, 'Episode $ep');
        expect(
          chapters[ep - 1].url,
          '$_baseUrl/$slug/streaming/$ep/720p/$tok/',
        );
      }
    });

    test('shares global maxMatches, maxChapters, and timeoutMs bounds across primary and fallbackPatterns', () async {
      const html = '''
<html><body>
<h1>Shared Bounds</h1>
<script>
"show/streaming/1/720p/aa11",
"show/streaming/2/720p/bb22",
"show/fb/3/720p/cc33",
"show/fb/4/720p/dd44",
"show/fb/5/720p/ee55"
</script>
</body></html>
''';
      stubHtml('/show/', html);
      final adapter = buildAdapter();

      // maxMatches=3: primary consumes 2 matches, fallback gets only 1.
      final matchCapped = await adapter.fetchDetail(
        'show',
        _config(
          container: null,
          inlineRegex: {
            'pattern': _defaultPattern,
            'id': '{1}/streaming/{2}/{3}/{4}',
            'title': 'Episode {2}',
            'url': '/{1}/streaming/{2}/{3}/{4}',
            'dedupeKey': '{2}',
            'sortKey': '{2}',
            'sortOrder': 'asc',
            'maxMatches': 3,
            'maxChapters': 10,
            'fallbackPatterns': [
              {
                'pattern': r'show/fb/(\d+)/(720p)/([a-f0-9]+)',
                'id': '{pageId}/streaming/{1}/{2}/{3}',
                'title': 'Episode {1}',
                'url': '/{pageId}/streaming/{1}/{2}/{3}',
                'dedupeKey': '{1}',
                'sortKey': '{1}',
              },
            ],
          },
        ),
      );
      expect(
        (matchCapped.content.chapters ?? []).map((c) => c.title).toList(),
        ['Episode 1', 'Episode 2', 'Episode 3'],
      );

      // Zero-width primary pattern consumes global maxMatches so fallback
      // cannot bypass the shared cap.
      final zeroWidthCapped = await adapter.fetchDetail(
        'show',
        _config(
          container: null,
          addCurrentPageAsChapter: true,
          defaultTitle: 'Watch',
          inlineRegex: {
            'pattern': r'z*',
            'maxMatches': 5,
            'fallbackPatterns': [
              {
                'pattern': r'show/fb/(\d+)/(720p)/([a-f0-9]+)',
                'id': '{pageId}/streaming/{1}/{2}/{3}',
                'title': 'Episode {1}',
                'url': '/{pageId}/streaming/{1}/{2}/{3}',
                'dedupeKey': '{1}',
              },
            ],
          },
        ),
      );
      expect(zeroWidthCapped.content.chapters, hasLength(1));
      expect(zeroWidthCapped.content.chapters!.first.title, 'Watch');

      // maxChapters=2 across primary + fallback.
      final chapterCapped = await adapter.fetchDetail(
        'show',
        _config(
          container: null,
          inlineRegex: {
            'pattern': _defaultPattern,
            'id': '{1}/streaming/{2}/{3}/{4}',
            'title': 'Episode {2}',
            'url': '/{1}/streaming/{2}/{3}/{4}',
            'dedupeKey': '{2}',
            'sortKey': '{2}',
            'sortOrder': 'asc',
            'maxMatches': 100,
            'maxChapters': 2,
            'fallbackPatterns': [
              {
                'pattern': r'show/fb/(\d+)/(720p)/([a-f0-9]+)',
                'id': '{pageId}/streaming/{1}/{2}/{3}',
                'title': 'Episode {1}',
                'url': '/{pageId}/streaming/{1}/{2}/{3}',
                'dedupeKey': '{1}',
                'sortKey': '{1}',
              },
            ],
          },
        ),
      );
      expect(
        (chapterCapped.content.chapters ?? []).map((c) => c.title).toList(),
        ['Episode 1', 'Episode 2'],
      );

      // Shared timeoutMs: primary keeps its valid Episode 1 match even when
      // multiple fallbacks hit catastrophic backtracking; 4 fallbacks x 150ms
      // would take >=600ms if each got a fresh timeout, whereas a shared 150ms
      // deadline stops well before 450ms.
      stubHtml(
        '/shared-timeout/',
        '"shared-timeout/streaming/1/720p/aa11" ${'a' * 35}!',
      );
      final sw = Stopwatch()..start();
      final timeoutDetail = await adapter.fetchDetail(
        'shared-timeout',
        _config(
          container: null,
          inlineRegex: {
            'pattern': _defaultPattern,
            'id': '{1}/streaming/{2}/{3}/{4}',
            'title': 'Episode {2}',
            'url': '/{1}/streaming/{2}/{3}/{4}',
            'dedupeKey': '{2}',
            'timeoutMs': 150,
            'fallbackPatterns': [
              {'pattern': r'(a|aa)+$'},
              {'pattern': r'(a|aa)+$'},
              {'pattern': r'(a|aa)+$'},
              {'pattern': r'(a|aa)+$'},
            ],
          },
        ),
      );
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(450));
      expect(timeoutDetail.content.chapters, hasLength(1));
      expect(
        timeoutDetail.content.chapters!.first.id,
        'shared-timeout/streaming/1/720p/aa11',
      );

      // Shared maxOutputChars/budgetExceeded: once primary overflows the
      // 512 KiB capture output budget, fallback is skipped entirely.
      final bigRef = 'x' * (600 * 1024);
      stubHtml('/shared-output-cap/', '"tok1:$bigRef" "show/fb/2/720p/bb22"');
      final outputCapDetail = await adapter.fetchDetail(
        'shared-output-cap',
        _config(
          container: null,
          addCurrentPageAsChapter: true,
          defaultTitle: 'Watch',
          inlineRegex: {
            'pattern': r'(tok1):([x]+)',
            'id': '{1}',
            'title': '{2}',
            'url': '/{1}',
            'fallbackPatterns': [
              {
                'pattern': r'show/fb/(\d+)/(720p)/([a-f0-9]+)',
                'id': '{pageId}/streaming/{1}/{2}/{3}',
                'title': 'Episode {1}',
                'url': '/{pageId}/streaming/{1}/{2}/{3}',
                'dedupeKey': '{1}',
              },
            ],
          },
        ),
      );
      expect(outputCapDetail.content.chapters, hasLength(1));
      expect(outputCapDetail.content.chapters!.first.title, 'Watch');

      // Inspected rule cap: at most 7 fallback entries are inspected after
      // primary, even when earlier fallbacks are rejected/invalid.
      final ruleCapDetail = await adapter.fetchDetail(
        'show',
        _config(
          container: null,
          addCurrentPageAsChapter: true,
          defaultTitle: 'Watch',
          inlineRegex: {
            'pattern': r'no-match',
            'fallbackPatterns': [
              {'pattern': '[bad1'},
              {'pattern': '[bad2'},
              {'pattern': '[bad3'},
              {'pattern': '[bad4'},
              {'pattern': '[bad5'},
              {'pattern': '[bad6'},
              {'pattern': '[bad7'},
              {
                'pattern': r'show/fb/(\d+)/(720p)/([a-f0-9]+)',
                'id': '{pageId}/streaming/{1}/{2}/{3}',
                'title': 'Episode {1}',
                'url': '/{pageId}/streaming/{1}/{2}/{3}',
                'dedupeKey': '{1}',
              },
            ],
          },
        ),
      );
      expect(ruleCapDetail.content.chapters, hasLength(1));
      expect(ruleCapDetail.content.chapters!.first.title, 'Watch');

      // Invalid fallback rule is skipped without breaking later valid rules.
      final skippedInvalid = await adapter.fetchDetail(
        'show',
        _config(
          container: null,
          inlineRegex: {
            'pattern': _defaultPattern,
            'id': '{1}/streaming/{2}/{3}/{4}',
            'title': 'Episode {2}',
            'url': '/{1}/streaming/{2}/{3}/{4}',
            'dedupeKey': '{2}',
            'sortKey': '{2}',
            'sortOrder': 'asc',
            'fallbackPatterns': [
              {'pattern': r'(a+)+$'},
              {'pattern': '[unclosed'},
              {
                'pattern': r'show/fb/(\d+)/(720p)/([a-f0-9]+)',
                'id': '{pageId}/streaming/{1}/{2}/{3}',
                'title': 'Episode {1}',
                'url': '/{pageId}/streaming/{1}/{2}/{3}',
                'dedupeKey': '{1}',
                'sortKey': '{1}',
              },
            ],
          },
        ),
      );
      expect(
        (skippedInvalid.content.chapters ?? []).map((c) => c.title).toList(),
        ['Episode 1', 'Episode 2', 'Episode 3', 'Episode 4', 'Episode 5'],
      );
    });
  });
}
