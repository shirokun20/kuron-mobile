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

    test('uploader query keeps creator type uploader', () {
      final split = ContentByTagScreen.splitTagQuery(
        'uploader:alice',
        hasTagRoute: true,
      );
      expect(split.tags, isEmpty);
      expect(split.artists, hasLength(1));
      expect(split.artists.single.tagType, 'uploader');
      expect(split.artists.single.value, 'alice');
    });

    test('studio query keeps creator type studio', () {
      final split = ContentByTagScreen.splitTagQuery(
        'studio:Studio A',
        hasTagRoute: true,
      );
      expect(split.tags, isEmpty);
      expect(split.artists, hasLength(1));
      expect(split.artists.single.tagType, 'studio');
      expect(split.artists.single.value, 'studio-a');
    });

    test('studio without tag route yields empty split', () {
      final split = ContentByTagScreen.splitTagQuery(
        'studio:alice',
        hasTagRoute: false,
      );
      expect(split.tags, isEmpty);
      expect(split.artists, isEmpty);
    });

    test('Uploader casing slugifies when not preserving raw', () {
      final split = ContentByTagScreen.splitTagQuery(
        'Uploader:Alice Smith',
        hasTagRoute: true,
      );
      expect(split.artists.single.tagType, 'uploader');
      expect(split.artists.single.value, 'alice-smith');
    });

    test('preserveRaw keeps CJK uploader value verbatim', () {
      final split = ContentByTagScreen.splitTagQuery(
        'uploader:上传者',
        hasTagRoute: true,
        preserveRaw: true,
      );
      expect(split.artists.single.tagType, 'uploader');
      expect(split.artists.single.value, '上传者');
    });

    test('blank uploader value yields empty split', () {
      final split = ContentByTagScreen.splitTagQuery(
        'uploader:',
        hasTagRoute: true,
      );
      expect(split.tags, isEmpty);
      expect(split.artists, isEmpty);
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

    test('scraper uploaderSearch counts as a tag route', () {
      expect(
        ContentByTagScreen.hasTagRouteForConfig({
          'scraper': {
            'urlPatterns': {'uploaderSearch': '/uploader/{tag}/'},
          },
        }),
        isTrue,
      );
    });

    test('scraper studioSearch counts as a tag route', () {
      expect(
        ContentByTagScreen.hasTagRouteForConfig({
          'scraper': {
            'urlPatterns': {'studioSearch': '/studio/{tag}/'},
          },
        }),
        isTrue,
      );
      expect(
        ContentByTagScreen.hasTagRouteForConfig({
          'api': {
            'endpoints': {'studioSearch': '/api/studio/{tag}'},
          },
        }),
        isFalse,
      );
      // Typed studio query without the pattern is unsupported.
      expect(
        ContentByTagScreen.isTagBrowsingUnsupported(
          sourceId: 'somevideo',
          tagQuery: 'studio:alice',
          hasTagRoute: true,
          rawConfig: {
            'scraper': {
              'urlPatterns': {'genreSearch': '/genre/{tag}/'},
            },
          },
        ),
        isTrue,
      );
      expect(
        ContentByTagScreen.isTagBrowsingUnsupported(
          sourceId: 'somevideo',
          tagQuery: 'studio:alice',
          hasTagRoute: true,
          rawConfig: {
            'scraper': {
              'urlPatterns': {
                'studioSearch': {
                  'url': '/studio/{tag}/',
                  'list': {'container': 'div'},
                },
              },
            },
          },
        ),
        isFalse,
      );
      // URL-only pattern without a list block is browse-unusable.
      expect(
        ContentByTagScreen.isTagBrowsingUnsupported(
          sourceId: 'somevideo',
          tagQuery: 'studio:alice',
          hasTagRoute: true,
          rawConfig: {
            'scraper': {
              'urlPatterns': {
                'studioSearch': {'url': '/studio/{tag}/'},
              },
            },
          },
        ),
        isTrue,
      );
    });

    test('api uploaderSearch endpoint alone does not count', () {
      expect(
        ContentByTagScreen.hasTagRouteForConfig({
          'api': {
            'endpoints': {'uploaderSearch': '/api/uploader/{tag}'},
          },
        }),
        isFalse,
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

    test(
      'creator query without its pattern is unsupported despite genre route',
      () {
        expect(
          ContentByTagScreen.isTagBrowsingUnsupported(
            sourceId: 'somevideo',
            tagQuery: 'uploader:alice',
            hasTagRoute: true,
            rawConfig: {
              'scraper': {
                'urlPatterns': {'genreSearch': '/genre/{tag}/'},
              },
            },
          ),
          isTrue,
        );
      },
    );

    test('creator query with its pattern stays supported', () {
      expect(
        ContentByTagScreen.isTagBrowsingUnsupported(
          sourceId: 'somevideo',
          tagQuery: 'author:alice',
          hasTagRoute: true,
          rawConfig: {
            'scraper': {
              'urlPatterns': {
                'authorSearch': {
                  'url': '/author/{tag}/',
                  'list': {'container': 'div'},
                },
              },
            },
          },
        ),
        isFalse,
      );
    });

    test('creator query on REST-primary source is unsupported despite scraper pattern', () {
      expect(
        ContentByTagScreen.isTagBrowsingUnsupported(
          sourceId: 'somevideo',
          tagQuery: 'uploader:alice',
          hasTagRoute: true,
          rawConfig: {
            'api': {'enabled': true},
            'scraper': {
              'urlPatterns': {'uploaderSearch': '/uploader/{tag}/'},
            },
          },
        ),
        isTrue,
      );
    });

    test('raw ehentai uploader query stays supported', () {
      expect(
        ContentByTagScreen.isTagBrowsingUnsupported(
          sourceId: 'ehentai',
          tagQuery: 'raw:f_search=uploader:alice',
          hasTagRoute: false,
        ),
        isFalse,
      );
    });

    test('creator query with missing config is unsupported even for comix', () {
      expect(
        ContentByTagScreen.isTagBrowsingUnsupported(
          sourceId: 'comix',
          tagQuery: 'uploader:alice',
          hasTagRoute: true,
        ),
        isTrue,
      );
    });

    test('creator query with malformed nested pattern is unsupported', () {
      expect(
        ContentByTagScreen.isTagBrowsingUnsupported(
          sourceId: 'somevideo',
          tagQuery: 'uploader:alice',
          hasTagRoute: true,
          rawConfig: {
            'scraper': {
              'urlPatterns': {
                'uploaderSearch': {'url': '/u/{tag}/', 'tagTransform': 42},
              },
            },
          },
        ),
        isTrue,
      );
    });

    test('creator query with exotic config shape degrades, never throws', () {
      expect(
        ContentByTagScreen.isTagBrowsingUnsupported(
          sourceId: 'somevideo',
          tagQuery: 'uploader:alice',
          hasTagRoute: true,
          rawConfig: {'scraper': 'junk', 'api': 42},
        ),
        isTrue,
      );
    });

    test('creator query beats comix exemption when pattern absent', () {
      expect(
        ContentByTagScreen.isTagBrowsingUnsupported(
          sourceId: 'comix',
          tagQuery: 'uploader:alice',
          hasTagRoute: true,
          rawConfig: {
            'scraper': {
              'urlPatterns': {'genreSearch': '/genre/{tag}/'},
            },
          },
        ),
        isTrue,
      );
    });

    test('preserveCase hybrid config preserves exact genre name', () {
      final cfg = {
        'api': {
          'enabled': true,
          'endpoints': {'genreSearch': '/api/browse?genres={tag}'},
        },
        'scraper': {
          'urlPatterns': {'detail': '/hentai/{id}/'},
          'selectors': {
            'detail': {
              'fields': {
                'genres': {'preserveCase': true},
              },
            },
          },
        },
      };
      expect(
        ContentByTagScreen.shouldPreserveRawTag(
          'genre:Big Breasts',
          const {},
          rawConfig: cfg,
        ),
        isTrue,
      );
      final split = ContentByTagScreen.splitTagQuery(
        'genre:Big Breasts',
        hasTagRoute: ContentByTagScreen.hasTagRouteForConfig(cfg),
        preserveRaw: ContentByTagScreen.shouldPreserveRawTag(
          'genre:Big Breasts',
          const {},
          rawConfig: cfg,
        ),
      );
      expect(split.tags.single.value, 'Big Breasts');
      expect(split.tags.single.tagType, 'genre');
      // Creator prefixes are not taxonomy case-preserved.
      expect(
        ContentByTagScreen.shouldPreserveRawTag(
          'author:Big Breasts',
          const {},
          rawConfig: cfg,
        ),
        isFalse,
      );
    });

    test('scraper slug config without preserveCase still slugifies', () {
      final cfg = {
        'scraper': {
          'urlPatterns': {
            'genreSearch': {'url': '/genre/{tag}/'},
          },
        },
      };
      expect(
        ContentByTagScreen.shouldPreserveRawTag(
          'genre:big-boobs',
          const {},
          rawConfig: cfg,
        ),
        isFalse,
      );
      final split = ContentByTagScreen.splitTagQuery(
        'genre:Big Boobs',
        hasTagRoute: true,
      );
      expect(split.tags.single.value, 'big-boobs');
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
