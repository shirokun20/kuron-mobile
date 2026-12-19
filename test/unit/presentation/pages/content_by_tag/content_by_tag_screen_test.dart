import 'package:flutter_test/flutter_test.dart';
import 'package:nhasixapp/presentation/pages/content_by_tag/content_by_tag_screen.dart';

void main() {
  group('ContentByTagScreen.splitTagQuery', () {
    test('author query keeps creator type', () {
      final split = ContentByTagScreen.splitTagQuery(
        'author:Jeon Sun-Wook',
        hasTagRoute: true,
      );

      expect(split.tags, isEmpty);
      expect(split.artists, hasLength(1));
      expect(split.artists.single.value, 'jeon-sun-wook');
      expect(split.artists.single.tagType, 'author');
    });

    test('artist query keeps creator type', () {
      final split = ContentByTagScreen.splitTagQuery(
        'artist:Yoo So-Nan',
        hasTagRoute: true,
      );

      expect(split.tags, isEmpty);
      expect(split.artists.single.tagType, 'artist');
      expect(split.artists.single.value, 'yoo-so-nan');
    });

    test('plain name becomes untyped tag', () {
      final split = ContentByTagScreen.splitTagQuery(
        'Big Breasts',
        hasTagRoute: true,
      );

      expect(split.tags, hasLength(1));
      expect(split.tags.single.value, 'big-breasts');
      expect(split.artists, isEmpty);
    });

    test('no routes stays text query', () {
      final split = ContentByTagScreen.splitTagQuery(
        'author:Jeon Sun-Wook',
        hasTagRoute: false,
      );

      expect(split.tags, isEmpty);
      expect(split.artists, isEmpty);
    });

    test('raw queries bypass splitting', () {
      final split = ContentByTagScreen.splitTagQuery(
        'raw:tag_id=9063',
        hasTagRoute: true,
      );

      expect(split.tags, isEmpty);
      expect(split.artists, isEmpty);
    });

    test('preserveRaw keeps spaces and casing for urlEncode author search', () {
      final split = ContentByTagScreen.splitTagQuery(
        'author:okitatsuki ai art',
        hasTagRoute: true,
        preserveRaw: true,
      );

      expect(split.tags, isEmpty);
      expect(split.artists, hasLength(1));
      expect(split.artists.single.tagType, 'author');
      expect(split.artists.single.value, 'okitatsuki ai art');
    });

    test('genre and tag prefixes populate structured tags', () {
      final genre = ContentByTagScreen.splitTagQuery(
        'genre:action',
        hasTagRoute: true,
      );
      expect(genre.artists, isEmpty);
      expect(genre.tags, hasLength(1));
      expect(genre.tags.single.tagType, 'genre');
      expect(genre.tags.single.value, 'action');

      final tag = ContentByTagScreen.splitTagQuery(
        'tag:censored',
        hasTagRoute: true,
      );
      expect(tag.tags, hasLength(1));
      expect(tag.tags.single.tagType, 'tag');
      expect(tag.tags.single.value, 'censored');
    });
  });

  group('ContentByTagScreen.hasTagRouteForConfig', () {
    test('scraper taxonomy routes count', () {
      expect(
        ContentByTagScreen.hasTagRouteForConfig({
          'scraper': {
            'urlPatterns': {'tagSearch': '/tag/{tag}/'},
          },
        }),
        isTrue,
      );
    });

    test('REST taxonomy endpoints count without a scraper block', () {
      expect(
        ContentByTagScreen.hasTagRouteForConfig({
          'api': {
            'endpoints': {'tagSearch': '/api/browse?genre={tag}'},
          },
        }),
        isTrue,
      );
    });

    test('hybrid REST+Scraper counts via api endpoints', () {
      expect(
        ContentByTagScreen.hasTagRouteForConfig({
          'scraper': {
            'urlPatterns': {'search': '/search?q={query}'},
          },
          'api': {
            'endpoints': {'genreSearch': '/api/genre/{tag}'},
          },
        }),
        isTrue,
      );
    });

    test('no taxonomy anywhere means no tag route', () {
      expect(
        ContentByTagScreen.hasTagRouteForConfig({
          'scraper': {
            'urlPatterns': {'search': '/search?q={query}'},
          },
        }),
        isFalse,
      );
      expect(ContentByTagScreen.hasTagRouteForConfig(null), isFalse);
      expect(ContentByTagScreen.hasTagRouteForConfig({}), isFalse);
    });

    test('sektedoujin-like config has no tag route', () {
      expect(
        ContentByTagScreen.hasTagRouteForConfig({
          'api': {
            'endpoints': {
              'allGalleries': '/api/galleries?page={page}',
              'search': '/api/search?q={query}&page={page}',
              'detail': '/api/gallery/{id}',
              'images': '/api/images/{id}',
            },
          },
          'features': {'chapters': true, 'download': true},
        }),
        isFalse,
      );
    });

    test('comix tagsSearch endpoint does not count as a tag route', () {
      // Comix keeps its intentional plain-keyword fallback instead.
      expect(
        ContentByTagScreen.hasTagRouteForConfig({
          'api': {
            'endpoints': {
              'browse': '/api/browse',
              'tagsSearch': '/api/tags?search={tag}',
            },
          },
          'navigation': {
            'tagQueryMapping': {
              'tag': {'mode': 'name'},
            },
          },
        }),
        isFalse,
      );
    });

    test('contentByTag flag counts only without a scraper block', () {
      expect(
        ContentByTagScreen.hasTagRouteForConfig({
          'features': {'contentByTag': true},
        }),
        isTrue,
      );
      expect(
        ContentByTagScreen.hasTagRouteForConfig({
          'features': {'contentByTag': true},
          'scraper': {
            'urlPatterns': {'search': '/search?q={query}'},
          },
        }),
        isFalse,
      );
    });
  });

  group('ContentByTagScreen.isTagBrowsingUnsupported', () {
    test('plain tag on a routeless source is unsupported', () {
      expect(
        ContentByTagScreen.isTagBrowsingUnsupported(
          sourceId: 'sektedoujin',
          tagQuery: 'Gangbang',
          hasTagRoute: false,
        ),
        isTrue,
      );
    });

    test('unresolvable genre prefix on a routeless source is unsupported', () {
      expect(
        ContentByTagScreen.isTagBrowsingUnsupported(
          sourceId: 'sektedoujin',
          tagQuery: 'genre:ecchi',
          hasTagRoute: false,
        ),
        isTrue,
      );
    });

    test('explicit raw routing always stays supported', () {
      expect(
        ContentByTagScreen.isTagBrowsingUnsupported(
          sourceId: 'sektedoujin',
          tagQuery: 'raw:tag_id=12345',
          hasTagRoute: false,
        ),
        isFalse,
      );
      expect(
        ContentByTagScreen.isTagBrowsingUnsupported(
          sourceId: 'ehentai',
          tagQuery: 'raw:f_search=language:english',
          hasTagRoute: false,
        ),
        isFalse,
      );
    });

    test('browse-all placeholders stay supported', () {
      expect(
        ContentByTagScreen.isTagBrowsingUnsupported(
          sourceId: 'sektedoujin',
          tagQuery: '{query}',
          hasTagRoute: false,
        ),
        isFalse,
      );
      expect(
        ContentByTagScreen.isTagBrowsingUnsupported(
          sourceId: 'sektedoujin',
          tagQuery: '   ',
          hasTagRoute: false,
        ),
        isFalse,
      );
    });

    test('sources with a tag route stay supported', () {
      expect(
        ContentByTagScreen.isTagBrowsingUnsupported(
          sourceId: 'hentaitv',
          tagQuery: 'Gangbang',
          hasTagRoute: true,
        ),
        isFalse,
      );
      expect(
        ContentByTagScreen.isTagBrowsingUnsupported(
          sourceId: 'nhentai',
          tagQuery: 'big-breasts',
          hasTagRoute: true,
        ),
        isFalse,
      );
    });

    test('comix keeps its intentional keyword fallback', () {
      expect(
        ContentByTagScreen.isTagBrowsingUnsupported(
          sourceId: 'comix',
          tagQuery: 'romance',
          hasTagRoute: false,
        ),
        isFalse,
      );
    });

    test('ehentai keeps its own query language', () {
      expect(
        ContentByTagScreen.isTagBrowsingUnsupported(
          sourceId: 'eHentai',
          tagQuery: 'language:english',
          hasTagRoute: false,
        ),
        isFalse,
      );
    });

    test('missing source id still blocks misleading searches', () {
      expect(
        ContentByTagScreen.isTagBrowsingUnsupported(
          sourceId: null,
          tagQuery: 'Gangbang',
          hasTagRoute: false,
        ),
        isTrue,
      );
    });
  });
}
