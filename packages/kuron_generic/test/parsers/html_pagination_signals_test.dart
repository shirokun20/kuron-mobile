// Phase 1.1 / 1.4 / 1.5: list-page `totalPages` signals in `extractListPage`.
//
// Covers: comma thousand separators ("1,327"), active/current page numbers
// on the last page, relative `page(N/)`, `[?&]page=N`, Livewire `gotoPage`,
// `data-page` anchors, and the last-page-evidence rule (Next / neighbor
// links alone keep `totalPages` null).
library;

import 'package:html/parser.dart' as html_parser;
import 'package:kuron_generic/src/parsers/generic_html_parser.dart';
import 'package:kuron_generic/src/parsers/html_field_extract.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

Map<String, dynamic> _fields() => {
  'id': {'selector': 'a.series', 'attribute': 'href', 'transform': 'slug'},
  'title': {'selector': '.ttl'},
};

Map<String, dynamic> _run(
  String html, {
  String? linksSelector,
  String? lastSelector,
  String pageUrl = 'https://site.test/list/',
}) {
  final parser = GenericHtmlParser(logger: Logger(level: Level.off));
  return extractListPage(
    parser,
    html_parser.parse(html),
    ListPageJob(
      container: '.card',
      fields: _fields(),
      linksSelector: linksSelector,
      lastSelector: lastSelector,
    ),
    pageUrl,
    'https://site.test',
  );
}

const _card =
    '<div class="card"><a class="series" href="https://site.test/m/one/"></a>'
    '<h4 class="ttl">One</h4></div>';

void main() {
  group('extractListPage totalPages signals', () {
    test('strips comma thousand separators ("1,327")', () {
      final result = _run(
        '<html><body>$_card'
        '<div class="pager"><a href="/list/page/1/">1</a>'
        '<a href="/list/page/1327/">1,327</a></div>'
        '</body></html>',
        linksSelector: '.pager a',
        lastSelector: '.pager a:last-child',
      );
      expect(result['totalPages'], 1327);
    });

    test('includes active current page on the last page', () {
      final result = _run(
        '<html><body>$_card'
        '<div class="pager"><a href="/tag/x/page/1/">1</a>'
        '<a href="/tag/x/page/2/">2</a>'
        '<span class="current">3</span></div>'
        '</body></html>',
        linksSelector: '.pager a',
        lastSelector: '.pager a:last-child',
        pageUrl: 'https://site.test/tag/x/page/3/',
      );
      expect(result['totalPages'], 3);
    });

    test('supports relative page(N/) hrefs (underhentai)', () {
      final result = _run(
        '<html><body>$_card'
        '<div class="post-pagination"><a href="page/2/">2</a>'
        '<a href="page/5/" rel="last">Last</a></div>'
        '</body></html>',
      );
      expect(result['totalPages'], 5);
    });

    test('supports [?&]page=N hrefs (hentaiworld)', () {
      final result = _run(
        '<html><body>$_card'
        '<div class="pager"><a href="/vids?page=3">3</a>'
        '<a href="/vids?page=9" rel="last">Last</a></div>'
        '</body></html>',
      );
      expect(result['totalPages'], 9);
    });

    test('supports trailing numeric list URL + data-page (rule34video)', () {
      final result = _run(
        '<html><body>$_card'
        '<div class="fs-pages"><a data-page="15233">15233</a>'
        '<a data-page="15234" rel="last">Last</a></div>'
        '</body></html>',
        pageUrl: 'https://site.test/c/15234/',
      );
      expect(result['totalPages'], 15234);
    });

    test('supports MacCMS /page/N.html last links', () {
      final result = _run(
        '<html><body>$_card'
        '<div class="pager"><a href="/vod/page/1/">1</a>'
        '<a href="/vod/page/137.html">137</a></div>'
        '</body></html>',
        linksSelector: '.pager a',
        lastSelector: '.pager a:last-child',
      );
      expect(result['totalPages'], 137);
    });

    test('supports Livewire gotoPage targets (hstream)', () {
      final result = _run(
        '<html><body>$_card'
        '<div class="pager">'
        '<a wire:click="gotoPage(1)">1</a>'
        '<a wire:click="gotoPage(72)">72</a>'
        '<a wire:click="gotoPage(\'next\')">Next</a>'
        '</div></body></html>',
        linksSelector: '.pager a',
        lastSelector: '.pager a:last-child',
      );
      expect(result['totalPages'], 72);
    });

    test('Next / neighbor links alone keep totalPages null', () {
      final parser = GenericHtmlParser(logger: Logger(level: Level.off));
      final result = extractListPage(
        parser,
        html_parser.parse(
          '<html><body>$_card'
          '<div class="pager"><a href="/anime/page/1/">1</a>'
          '<a href="/anime/page/2/">2</a>'
          '<a class="next" href="/anime/page/2/">Next</a></div>'
          '</body></html>',
        ),
        ListPageJob(
          container: '.card',
          fields: _fields(),
          nextSelector: '.pager a.next',
          linksSelector: '.pager a',
        ),
        'https://site.test/anime/',
        'https://site.test',
      );
      expect(result['totalPages'], isNull);
      expect(result['hasNextByLink'], isTrue);
    });

    test('supports bare numeric Last hrefs (zinmanga "8158")', () {
      final result = _run(
        '<html><body>$_card'
        '<div class="pager"><a class="num" href="1">1</a>'
        '<a class="num" href="2">2</a>'
        '<a class="last" href="8158">Last</a></div>'
        '</body></html>',
        // linksSelector must not overlap the Last anchor, so 8158 can
        // only come from the independent lastSelector branch.
        linksSelector: '.pager a.num',
        lastSelector: '.pager a.last',
      );
      expect(result['totalPages'], 8158);
    });

    test('supports bare numeric Last href with query (zinmanga search)', () {
      final result = _run(
        '<html><body>$_card'
        '<div class="pager">'
        '<a class="last" href="25?post_type=wp-manga&amp;s=hero">Last</a>'
        '</div></body></html>',
        lastSelector: '.pager a.last',
        pageUrl: 'https://site.test/?post_type=wp-manga&s=hero',
      );
      expect(result['totalPages'], 25);
    });

    test(
      'bare numeric Last falls back to last-link text when href unusable',
      () {
        final result = _run(
          '<html><body>$_card'
          '<div class="pager">'
          '<a class="last" href="#">1974</a>'
          '</div></body></html>',
          lastSelector: '.pager a.last',
        );
        expect(result['totalPages'], 1974);
      },
    );

    test(
      'extractEnabledLinkUrl resolves siblings for slash-less page routes',
      () {
        // Slash-less page route + bare sibling number: normal RFC
        // resolution replaces the last segment (`/list/page/2` + `3`
        // -> `/list/page/3`), never appends (`/list/page/2/3`).
        final siblingDoc = html_parser.parse(
          '<html><body><a class="next" href="3">3</a></body></html>',
        );
        expect(
          extractEnabledLinkUrl(
            siblingDoc,
            '.next',
            baseUrl: 'https://site.test/list/page/2',
          ),
          'https://site.test/list/page/3',
        );
        // Confirmed directory base (trailing slash): relative hrefs
        // resolve as appends.
        final dirDoc = html_parser.parse(
          '<html><body><a class="next" href="page/3/">Next</a></body></html>',
        );
        expect(
          extractEnabledLinkUrl(
            dirDoc,
            '.next',
            baseUrl: 'https://site.test/list/',
          ),
          'https://site.test/list/page/3/',
        );
      },
    );

    test('all-anchor fallback scan rejects bare numeric hrefs', () {
      // No links/last selectors configured: bare numeric hrefs from the
      // generic anchor scan must not become a total (content links like
      // `href="999"` are not pager evidence).
      final result = _run(
        '<html><body>$_card'
        '<a href="999">999</a><a href="12345">12345</a>'
        '</body></html>',
      );
      expect(result['totalPages'], isNull);
    });

    test('zero and negative page numbers are rejected as totals', () {
      final zero = _run(
        '<html><body>$_card'
        '<div class="pager"><a href="/list/page/0/">0</a></div>'
        '</body></html>',
        linksSelector: '.pager a',
        lastSelector: '.pager a:last-child',
      );
      expect(zero['totalPages'], isNull);

      final negative = _run(
        '<html><body>$_card'
        '<div class="pager"><a data-page="-5" href="#">-5</a></div>'
        '</body></html>',
        linksSelector: '.pager a',
        lastSelector: '.pager a:last-child',
      );
      expect(negative['totalPages'], isNull);
    });

    test('invalid Last href falls through to text despite neighbor links', () {
      final result = _run(
        '<html><body>$_card'
        '<div class="pager"><a class="num" href="1">1</a>'
        '<a class="num" href="2">2</a>'
        '<a class="last" href="#">1974</a></div>'
        '</body></html>',
        // linksSelector must not overlap the Last anchor, so 1974 can
        // only come from the independent lastSelector branch.
        linksSelector: '.pager a.num',
        lastSelector: '.pager a.last',
      );
      expect(result['totalPages'], 1974);
    });

    test('extractEnabledLinkUrl returns null for unparseable baseUrl', () {
      final doc = html_parser.parse(
        '<html><body><a class="next" href="/page/2/">Next</a></body></html>',
      );
      expect(extractEnabledLinkUrl(doc, '.next', baseUrl: '::bad::'), isNull);
    });

    test('fallback scan without last evidence keeps totalPages null', () {
      final result = _run(
        '<html><body>$_card'
        '<a href="/jav/page/4/">4</a>'
        '<a href="/jav/page/5/">Next</a></body></html>',
      );
      expect(result['totalPages'], isNull);
    });
  });

  group('splitDelimiter', () {
    test('multi node list splits combined genre text', () {
      final parser = GenericHtmlParser(logger: Logger(level: Level.off));
      final doc = html_parser.parse(
        '<html><body><div class="card">'
        '<div class="genres">Action, Adventure, Fantasy, Shounen</div>'
        '</div></body></html>',
      );
      final el = doc.querySelector('.card')!;
      final fields = extractElementFields(parser, el, {
        'genres': {'selector': '.genres', 'multi': true, 'splitDelimiter': ','},
      }, 'https://site.test');
      expect(fields['genres'], ['Action', 'Adventure', 'Fantasy', 'Shounen']);
    });

    test('single document value splits into a trimmed list', () {
      final parser = GenericHtmlParser(logger: Logger(level: Level.off));
      final doc = html_parser.parse(
        '<html><body><div class="genres">Action, Adventure,Fantasy </div>'
        '</body></html>',
      );
      final fields = extractDocumentFields(parser, doc, {
        'genres': {'selector': '.genres', 'splitDelimiter': ','},
      }, 'https://site.test');
      expect(fields['genres'], ['Action', 'Adventure', 'Fantasy']);
    });

    test('no delimiter leaves values untouched', () {
      final parser = GenericHtmlParser(logger: Logger(level: Level.off));
      final doc = html_parser.parse(
        '<html><body><div class="genres">Action, Adventure</div>'
        '</body></html>',
      );
      final fields = extractDocumentFields(parser, doc, {
        'genres': {'selector': '.genres'},
      }, 'https://site.test');
      expect(fields['genres'], 'Action, Adventure');
    });
  });

  test('lastSelector text fraction extracts totalPages (xduanju 1 / 86)', () {
    final parser = GenericHtmlParser(logger: Logger(level: Level.off));
    final doc = html_parser.parse(
      '<html><body>'
      '<div class="cards"><a class="drama-card" href="/drama/abc"><h3>T</h3></a></div>'
      '<div class="pager"><span>1 / 86</span><a href="/explore?sort=new&amp;page=2">Next</a></div>'
      '</body></html>',
    );
    final result = extractListPage(
      parser,
      doc,
      const ListPageJob(
        container: '.cards > a.drama-card',
        fields: {
          'id': {'selector': 'self', 'attribute': 'href'},
          'title': {'selector': 'h3'},
        },
        nextSelector: '.pager span + a[href]',
        lastSelector: '.pager span',
      ),
      'https://xduanju.net/explore?sort=new',
      'https://xduanju.net',
    );
    expect(result['totalPages'], 86);
    expect(result['hasNextByLink'], isTrue);
  });
}
