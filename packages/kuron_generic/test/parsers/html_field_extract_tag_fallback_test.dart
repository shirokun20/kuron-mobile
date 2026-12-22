// Detail taxonomy fallback for [extractDocumentFields].
///
/// Covers the mangadistrict/Madara shape (`tags.selector:
/// '.genres-content a'` matching nothing): genres recovered from JSON-LD
/// `genre` metadata and main-content taxonomy links, suppression when the
/// configured selector already yields tags, and chrome exclusion
/// (`nav`/`header`/`footer`/`.menu`/`.sidebar`/`.related`).
library;

import 'package:html/parser.dart' as html_parser;
import 'package:kuron_generic/src/parsers/generic_html_parser.dart';
import 'package:kuron_generic/src/parsers/html_field_extract.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

GenericHtmlParser _parser() =>
    GenericHtmlParser(logger: Logger(level: Level.off));

Map<String, dynamic> _extract(String html, Map<String, dynamic> fieldsConfig) =>
    extractDocumentFields(
      _parser(),
      html_parser.parse(html),
      fieldsConfig,
      'https://site.test',
    );

/// Mangadistrict-shaped tags field: plain multi selector, no tag objects.
Map<String, dynamic> _tagsField() => {
  'title': {'selector': 'h1.entry-title'},
  'tags': {'selector': '.genres-content a', 'multi': true},
};

List<Map<String, dynamic>> _tagObjectsOf(Map<String, dynamic> result) =>
    ((result['tagObjects'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .toList();

void main() {
  group('extractDocumentFields() — tag/genre fallback', () {
    test(
      'JSON-LD fallback when selector matches nothing (Map, genre List)',
      () {
        const html = '''
<html><head>
<script type="application/ld+json">
{"@context":"https://schema.org","@type":"Article",
 "headline":"MTP Solo","genre":["Action","Fantasy"]}
</script>
</head><body>
<main><section class="profile-manga">
<h1 class="entry-title">MTP Solo</h1>
<div class="genres-content"></div>
</section></main>
</body></html>
''';
        final result = _extract(html, _tagsField());
        final rows = _tagObjectsOf(result);
        expect(rows, hasLength(2));
        expect(rows[0]['name'], 'Action');
        expect(rows[0]['type'], 'genre');
        expect(rows[0]['slug'], 'action');
        expect(rows[0]['url'], '');
        expect(rows[1]['name'], 'Fantasy');
        expect(rows[1]['type'], 'genre');
        expect(rows[1]['slug'], 'fantasy');
      },
    );

    test('JSON-LD @graph with comma-separated genre string', () {
      const html = '''
<html><head>
<script type="application/ld+json">
{"@context":"https://schema.org","@graph":[
 {"@type":"WebSite","name":"site"},
 {"@type":"Article","headline":"MTP Solo","genre":"Action, Fantasy"}]}
</script>
</head><body>
<main><section class="profile-manga">
<h1 class="entry-title">MTP Solo</h1>
</section></main>
</body></html>
''';
      final result = _extract(html, _tagsField());
      final rows = _tagObjectsOf(result);
      expect(rows.map((r) => r['name']), containsAll(['Action', 'Fantasy']));
      expect(rows.every((r) => r['type'] == 'genre'), isTrue);
    });

    test('no fallback when configured selector already yields tags', () {
      const html = '''
<html><head>
<script type="application/ld+json">{"genre":["Isekai"]}</script>
</head><body>
<main><div class="genres-content">
<a href="/genre/action/">Action</a>
</div></main>
</body></html>
''';
      final result = _extract(html, {
        'title': {'selector': 'h1.entry-title'},
        'tags': {
          'selector': '.genres-content a',
          'multi': true,
          'extractTagObjects': true,
        },
      });
      final rows = _tagObjectsOf(result);
      expect(rows, hasLength(1));
      expect(rows.single['name'], 'Action');
      expect(rows.single['type'], 'genre');
      expect(rows.single['url'], '/genre/action/');
    });

    test('scoped href extraction inside .profile-manga / section '
        'when JSON-LD is absent', () {
      const html = '''
<html><body>
<main><section class="profile-manga">
<h1 class="entry-title">MTP Solo</h1>
<div class="genres-content"></div>
<p class="meta">
<a href="/publication-genre/action/">Action</a>
<a href="/publication-tag/completed/">#Completed</a>
<a href="https://site.test/publication-genre/fantasy/">Fantasy</a>
</p>
</section></main>
</body></html>
''';
      final result = _extract(html, _tagsField());
      final rows = _tagObjectsOf(result);
      expect(rows, hasLength(3));

      final genres = rows.where((r) => r['type'] == 'genre').toList();
      expect(genres.map((r) => r['name']), containsAll(['Action', 'Fantasy']));
      final action = genres.singleWhere((r) => r['name'] == 'Action');
      expect(action['slug'], 'action');
      expect(action['url'], '/publication-genre/action/');

      final tags = rows.where((r) => r['type'] == 'tag').toList();
      expect(tags, hasLength(1));
      expect(tags.single['name'], 'Completed');
      expect(tags.single['slug'], 'completed');
      expect(tags.single['url'], '/publication-tag/completed/');
    });

    test(
      'prefers scoped href rows and merges JSON-LD without duplicate name',
      () {
        const html = '''
<html><head>
<script type="application/ld+json">{"genre":["Action","Isekai"]}</script>
</head><body>
<main><section class="profile-manga">
<h1 class="entry-title">MTP Solo</h1>
<a href="/publication-genre/action/">Action</a>
</section></main>
</body></html>
''';
        final result = _extract(html, _tagsField());
        final rows = _tagObjectsOf(result);
        expect(rows.map((r) => r['name']), ['Action', 'Isekai']);
        // The href row keeps its real URL/slug; the JSON-LD twin is dropped.
        expect(rows.first['url'], '/publication-genre/action/');
        expect(rows.first['slug'], 'action');
        expect(rows.last['url'], '');
      },
    );

    test('ignores matching taxonomy links inside nav, header, footer', () {
      const html = '''
<html><body>
<header><a href="/publication-genre/header-genre/">Header Genre</a></header>
<nav class="menu">
<a href="/publication-genre/nav-genre/">Nav Genre</a>
<a href="/publication-tag/nav-tag/">Nav Tag</a>
</nav>
<div class="sidebar"><a href="/tag/sidebar-tag/">Sidebar Tag</a></div>
<main><section class="profile-manga">
<h1 class="entry-title">MTP Solo</h1>
</section></main>
<footer><a href="/publication-tag/footer-tag/">Footer Tag</a></footer>
<div class="related"><a href="/genre/related-genre/">Related</a></div>
</body></html>
''';
      final result = _extract(html, _tagsField());
      expect(result.containsKey('tagObjects'), isFalse);
    });

    test('no fallback at all when config declares no taxonomy field', () {
      const html = '''
<html><head>
<script type="application/ld+json">{"genre":["Action"]}</script>
</head><body>
<main><h1 class="entry-title">MTP Solo</h1></main>
</body></html>
''';
      final result = _extract(html, {
        'title': {'selector': 'h1.entry-title'},
      });
      expect(result.containsKey('tagObjects'), isFalse);
    });
  });

  group('taxonomyPrefixFromPattern', () {
    test('cuts a Map url template at the first placeholder', () {
      expect(
        taxonomyPrefixFromPattern({'url': '/publication-genre/{tag}/'}),
        '/publication-genre/',
      );
    });

    test('cuts a String url template, keeping only the static prefix', () {
      expect(taxonomyPrefixFromPattern('/genre/{tag}/page/{page}/'), '/genre/');
    });

    test('returns null for missing, empty, or root-only patterns', () {
      expect(taxonomyPrefixFromPattern(null), isNull);
      expect(taxonomyPrefixFromPattern({'url': ''}), isNull);
      expect(taxonomyPrefixFromPattern('/{tag}/'), isNull);
    });
  });

  group('extractFallbackTagRows() — custom prefixes', () {
    test('honors caller-supplied genre prefixes', () {
      final doc = html_parser.parse('''
<html><body><main>
<a href="/kategori/aksi/">Aksi</a>
<a href="/genre/drama/">Drama</a>
</main></body></html>
''');
      final rows = extractFallbackTagRows(
        doc,
        genrePrefixes: const ['/kategori/'],
      );
      expect(rows.map((r) => r['name']), ['Aksi']);
      expect(rows.single['type'], 'genre');
      expect(rows.single['slug'], 'aksi');
    });

    test('supports Keiyoushi multi-theme prefixes, -genre/-tag suffix, and containers', () {
      final doc = html_parser.parse('''
        <html><body>
          <div class="manga-info-top">
            <a href="/genres/isekai/">Isekai</a>
            <a href="/doujin-genre/comedy/">Comedy</a>
            <a href="/the-loai/huyen-huyen/">Huyen Huyen</a>
            <a href="/tags/full-color/">#Full Color</a>
          </div>
          <div class="mgen">
            <a href="/series-genre/action/">Action</a>
          </div>
        </body></html>
      ''');

      final rows = extractFallbackTagRows(doc);
      expect(rows.map((r) => '${r['type']}:${r['name']}:${r['slug']}'), [
        'genre:Isekai:isekai',
        'genre:Comedy:comedy',
        'genre:Huyen Huyen:huyen-huyen',
        'tag:Full Color:full-color',
        'genre:Action:action',
      ]);
    });

    test('strips .html and .htm extensions from extracted tag slugs', () {
      const html = '''
<html><body>
<div class="cate">
  <a href="/vod/search/class/AI%E7%9F%AD%E5%89%A7.html">#AI短剧</a>
  <a href="/tag/romance.htm">Romance</a>
</div>
</body></html>
''';
      final result = _extract(html, {
        'tags': {
          'selector': '.cate a',
          'multi': true,
          'extractTagObjects': true,
          'tagType': 'genre',
          'transform': 'cleanText',
          'regex': r'^#?(.+)$',
        },
      });
      final rows = _tagObjectsOf(result);
      expect(rows, hasLength(2));
      expect(rows[0]['name'], 'AI短剧');
      expect(rows[0]['slug'], 'ai短剧');
      expect(rows[1]['name'], 'Romance');
      expect(rows[1]['slug'], 'romance');
    });

    test('groupSelector types tags from the preceding dt label', () {
      // Koakuma `/g/{id}` shape: `<dl><dt>` namespace + `<dd><ul><li><a>`
      // with single-segment `/tags/<slug>` hrefs — URL-segment derivation
      // would type every row "tags"; the dt label must win.
      const html = '''
<html><body>
<dl>
  <dt>language</dt>
  <dd><ul class="flex flex-wrap gap-1">
    <li class="max-w-full"><a href="/tags/english">english</a></li>
    <li class="max-w-full"><a href="/tags/japanese">japanese</a></li>
  </ul></dd>
  <dt>artist</dt>
  <dd><ul class="flex flex-wrap gap-1">
    <li class="max-w-full"><a href="/tags/sasamori-tomoe">sasamori tomoe</a></li>
  </ul></dd>
  <dt>female</dt>
  <dd><ul class="flex flex-wrap gap-1">
    <li class="max-w-full"><a href="/tags/big-breasts">big breasts</a></li>
  </ul></dd>
  <dt>uploader</dt>
  <dd><ul class="flex flex-wrap gap-1">
    <li class="max-w-full"><a href="/tags/someuser">someuser</a></li>
  </ul></dd>
</dl>
</body></html>
''';
      final result = _extract(html, {
        'tags': {
          'selector': 'dl a[href^="/tags/"]',
          'multi': true,
          'extractTagObjects': true,
          'groupSelector': 'dt',
        },
      });
      final rows = _tagObjectsOf(result);
      expect(rows.map((r) => '${r['type']}:${r['name']}').toList(), [
        'language:english',
        'language:japanese',
        'artist:sasamori tomoe',
        'female:big breasts',
        'uploader:someuser',
      ]);
      expect(rows[2]['slug'], 'sasamori-tomoe');
      expect(rows[2]['url'], '/tags/sasamori-tomoe');
    });
  });
}
