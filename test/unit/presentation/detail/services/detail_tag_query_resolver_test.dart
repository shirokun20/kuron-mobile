import 'package:flutter_test/flutter_test.dart';

import '../../../../support/ext_config_loader.dart';

import 'package:nhasixapp/presentation/detail/services/detail_tag_query_resolver.dart';

void main() {
  group('DetailTagQueryResolver', () {
    const resolver = DetailTagQueryResolver();

    test(
      'returns explicit mapping failure when required mapping cannot resolve',
      () {
        final result = resolver.resolve(
          sourceId: 'komiktap',
          tagName: 'action',
          tagType: 'tag',
          rawConfig: {
            'navigation': {
              'tagQueryMapping': {
                'tag': {
                  'param': 'genre_id',
                  'valueSource': 'tagId',
                  'requiredPattern': r'^\d+$',
                },
              },
            },
          },
        );

        expect(result.explicitMappingFailed, isTrue);
        expect(result.query, isEmpty);
      },
    );
    test('comix tag tap becomes plain keyword (genre path unreachable)', () {
      final result = resolver.resolve(
        sourceId: 'comix',
        tagName: 'Romance',
        tagType: 'tag',
        tagId: '1',
        rawConfig: const {
          'scraper': {
            'urlPatterns': {
              'tagSearch': {'url': '/tag/{tag}'},
            },
          },
        },
      );

      expect(result.explicitMappingFailed, isFalse);
      expect(result.query, 'romance');
    });

    test('comix multi-word tag becomes spaced keyword, not slug', () {
      final result = resolver.resolve(
        sourceId: 'comix',
        tagName: 'School Life',
        tagType: 'tag',
        rawConfig: const {
          'scraper': {
            'urlPatterns': {
              'tagSearch': {'url': '/tag/{tag}'},
            },
          },
        },
      );

      expect(result.query, 'school life');
    });
    test('builds E-Hentai namespace query with quoted values', () {
      final result = resolver.resolve(
        sourceId: 'ehentai',
        tagName: 'ai generated',
        tagId: 'other:ai generated',
        tagType: 'other',
      );

      expect(result.explicitMappingFailed, isFalse);
      expect(result.query, 'raw:f_search=other:"ai generated"');
    });

    test('builds nhentai numeric tag query', () {
      final result = resolver.resolve(
        sourceId: 'nhentai',
        tagName: 'big breasts',
        tagId: '12345',
        tagType: 'tag',
      );

      expect(result.query, 'raw:tag_id=12345');
    });
    test('nhentai artist resolves via explicit mapping to tag_id', () {
      final result = resolver.resolve(
        sourceId: 'nhentai',
        tagName: 'koari',
        tagId: '9063',
        tagType: 'artist',
        rawConfig: {
          'navigation': {
            'tagQueryMapping': {
              'artist': {
                'mode': 'rawParam',
                'param': 'tag_id',
                'valueSource': 'tagId',
                'requiredPattern': r'^\d+$',
              },
              'default': {
                'mode': 'rawParam',
                'param': 'tag_id',
                'valueSource': 'tagId',
                'requiredPattern': r'^\d+$',
              },
            },
          },
        },
      );

      expect(result.explicitMappingFailed, isFalse);
      expect(result.query, 'raw:tag_id=9063');
    });

    test('nhentai author resolves via explicit mapping to tag_id', () {
      final result = resolver.resolve(
        sourceId: 'nhentai',
        tagName: 'somebody',
        tagId: '4242',
        tagType: 'author',
        rawConfig: {
          'navigation': {
            'tagQueryMapping': {
              'author': {
                'mode': 'rawParam',
                'param': 'tag_id',
                'valueSource': 'tagId',
                'requiredPattern': r'^\d+$',
              },
              'default': {
                'mode': 'rawParam',
                'param': 'tag_id',
                'valueSource': 'tagId',
                'requiredPattern': r'^\d+$',
              },
            },
          },
        },
      );

      expect(result.explicitMappingFailed, isFalse);
      expect(result.query, 'raw:tag_id=4242');
    });

    test('applies explicit mapping transform and resolved tag id', () {
      final result = resolver.resolve(
        sourceId: 'komiktap',
        tagName: 'Mika',
        tagType: 'artist',
        rawConfig: {
          'navigation': {
            'tagQueryMapping': {
              'artist': {
                'param': 'f_search',
                'valueSource': 'tagIdOrName',
                'valuePrefix': 'artist:',
                'transform': 'lowercase',
              },
            },
          },
        },
        resolveTagIdFromLoadedContent: (_, _) => 'MiKA',
      );

      expect(result.explicitMappingFailed, isFalse);
      expect(result.query, 'raw:f_search=artist:mika');
    });

    test('builds genre query for generic sources when genreSearch exists', () {
      final result = resolver.resolve(
        sourceId: 'komiktap',
        tagName: 'Action Comedy',
        tagType: 'tag',
        rawConfig: {
          'scraper': {
            'urlPatterns': {
              'genreSearch': {'url': '/genre/{tag}'},
            },
          },
          'navigation': {'genreQueryPrefix': 'genre:', 'genreTagType': 'genre'},
        },
      );

      expect(result.query, 'genre:action-comedy');
    });

    // Hybrid REST-primary + scraper-detail (hentaitv/animeidhentai shape):
    // no scraper genreSearch pattern, REST api taxonomy endpoints exist,
    // and the genres detail field declares preserveCase. The endpoints
    // key on the exact display name, so the href slug must not win.
    Map<String, dynamic> hybridRestConfig({required bool preserveCase}) => {
      'api': {
        'enabled': true,
        'endpoints': {
          'genreSearch': '/api/browse?page={page}&genres={tag}',
          'tagSearch': '/api/browse?page={page}&genres={tag}',
        },
      },
      'scraper': {
        'urlPatterns': {
          'detail': '/hentai/{id}/',
          'chapter': '/hentai/{id}/1/',
        },
        'selectors': {
          'detail': {
            'fields': {
              'genres': {
                'selector': 'a[href*="/genre/"]',
                'multi': true,
                'extractTagObjects': true,
                'tagType': 'genre',
                if (preserveCase) 'preserveCase': true,
              },
            },
          },
        },
      },
    };

    test('REST preserveCase sends exact display name for genre taps', () {
      final cfg = hybridRestConfig(preserveCase: true);
      expect(
        resolver
            .resolve(
              sourceId: 'hentaitv',
              tagName: 'Big Breasts',
              tagId: 'big-breasts',
              tagType: 'genre',
              tagSlug: 'big-breasts',
              rawConfig: cfg,
            )
            .query,
        'genre:Big Breasts',
      );
      expect(
        resolver
            .resolve(
              sourceId: 'animeidhentai',
              tagName: 'anal',
              tagId: 'anal',
              tagType: 'genre',
              tagSlug: 'anal',
              rawConfig: cfg,
            )
            .query,
        'genre:anal',
      );
      expect(
        resolver
            .resolve(
              sourceId: 'hentaitv',
              tagName: 'Big Breasts',
              tagId: 'big-breasts',
              tagType: 'tag',
              tagSlug: 'big-breasts',
              rawConfig: cfg,
            )
            .query,
        'tag:Big Breasts',
      );
    });

    test('REST without preserveCase slugifies the display name', () {
      expect(
        resolver
            .resolve(
              sourceId: 'some-rest',
              tagName: 'Big Breasts',
              tagType: 'genre',
              rawConfig: hybridRestConfig(preserveCase: false),
            )
            .query,
        'genre:big-breasts',
      );
    });

    test('scraper configs keep sending the href slug untouched', () {
      final cfg = {
        'scraper': {
          'urlPatterns': {
            'genreSearch': {
              'url': '/genre/{tag}/',
              'list': {'container': 'div'},
            },
          },
        },
      };
      expect(
        resolver
            .resolve(
              sourceId: 'hdongman',
              tagName: 'Big Boobs',
              tagId: 'big-boobs',
              tagType: 'genre',
              tagSlug: 'big-boobs',
              rawConfig: cfg,
            )
            .query,
        'genre:big-boobs',
      );
      expect(
        resolver
            .resolve(
              sourceId: 'some-scraper',
              tagName: '2.5D',
              tagId: '2-5d',
              tagType: 'genre',
              tagSlug: '2-5d',
              rawConfig: cfg,
            )
            .query,
        'genre:2-5d',
      );
    });
    test('typed taps reach their own archive, never genreSearch', () {
      // hentai4free: separate /hentai-tag/ vs /hentai-genre/ vs
      // /hentai-author/ vs /hentai-artist/ archives, no navigation block.
      Map<String, dynamic> config() => {
        'scraper': {
          'urlPatterns': {
            'genreSearch': {'url': '/hentai-genre/{tag}/'},
            'tagSearch': {'url': '/hentai-tag/{tag}/'},
            'authorSearch': {'url': '/hentai-author/{tag}/'},
            'artistSearch': {'url': '/hentai-artist/{tag}/'},
          },
        },
      };
      expect(
        resolver
            .resolve(
              sourceId: 'hentai4freenet',
              tagName: 'big breasts',
              tagId: 'big-breasts',
              tagType: 'tag',
              rawConfig: config(),
            )
            .query,
        'tag:big-breasts',
      );
      expect(
        resolver
            .resolve(
              sourceId: 'hentai4freenet',
              tagName: 'nyan kotatsu',
              tagId: 'nyan-kotatsu',
              tagType: 'author',
              rawConfig: config(),
            )
            .query,
        'author:nyan-kotatsu',
      );
      expect(
        resolver
            .resolve(
              sourceId: 'hentai4freenet',
              tagName: 'nyaruko',
              tagType: 'artist',
              rawConfig: config(),
            )
            .query,
        'artist:nyaruko',
      );
      expect(
        resolver
            .resolve(
              sourceId: 'hentai4freenet',
              tagName: 'Doujinshi',
              tagId: 'doujinshi',
              tagType: 'genre',
              rawConfig: config(),
            )
            .query,
        'genre:doujinshi',
      );
    });

    test(
      'uploader tap routes to uploaderSearch on non-REST-primary source',
      () {
        final result = resolver.resolve(
          sourceId: 'somevideo',
          tagName: 'Alice Smith',
          tagType: 'uploader',
          rawConfig: {
            'api': {'enabled': true},
            'scraper': {
              'urlPatterns': {
                'home': {'url': '/'},
                'uploaderSearch': {'url': '/uploader/{tag}/'},
              },
            },
          },
        );
        expect(result.explicitMappingFailed, isFalse);
        expect(result.query, 'uploader:alice-smith');
      },
    );

    test('Uploader casing routes the same', () {
      final result = resolver.resolve(
        sourceId: 'somevideo',
        tagName: 'Alice Smith',
        tagType: 'Uploader',
        rawConfig: {
          'scraper': {
            'urlPatterns': {
              'uploaderSearch': {'url': '/uploader/{tag}/'},
            },
          },
        },
      );
      expect(result.query, 'uploader:alice-smith');
    });

    test(
      'creator tap without creator pattern fails explicitly, never plain name',
      () {
        for (final type in ['uploader', 'author', 'artist', 'studio']) {
          final result = resolver.resolve(
            sourceId: 'hentaihaven',
            tagName: 'Some Studio',
            tagType: type,
            rawConfig: {
              'scraper': {
                'urlPatterns': {
                  'genreSearch': {'url': '/genre/{tag}/'},
                },
              },
            },
          );
          expect(result.explicitMappingFailed, isTrue, reason: type);
          expect(result.query, isEmpty, reason: type);
        }
      },
    );

    test(
      'REST-primary uploader tap fails even when uploaderSearch declared',
      () {
        final result = resolver.resolve(
          sourceId: 'somevideo',
          tagName: 'Alice',
          tagType: 'uploader',
          rawConfig: {
            'api': {'enabled': true},
            'scraper': {
              'urlPatterns': {
                'uploaderSearch': {'url': '/uploader/{tag}/'},
              },
            },
          },
        );
        expect(result.explicitMappingFailed, isTrue);
        expect(result.query, isEmpty);
      },
    );

    test('creator never becomes genre query via genreTagType alias', () {
      final result = resolver.resolve(
        sourceId: 'somevideo',
        tagName: 'Alice',
        tagType: 'author',
        rawConfig: {
          'scraper': {
            'urlPatterns': {
              'genreSearch': {'url': '/genre/{tag}/'},
            },
          },
          'navigation': {
            'genreQueryPrefix': 'genre:',
            'genreTagType': 'author',
          },
        },
      );
      expect(result.explicitMappingFailed, isTrue);
      expect(result.query, isEmpty);
    });

    test('CJK creator name with ASCII slug and numeric id uses slug', () {
      final result = resolver.resolve(
        sourceId: 'somevideo',
        tagName: '上传者',
        tagId: '42',
        tagSlug: 'alice',
        tagType: 'uploader',
        rawConfig: {
          'scraper': {
            'urlPatterns': {
              'uploaderSearch': {'url': '/uploader/{tag}/'},
            },
          },
        },
      );
      expect(result.query, 'uploader:alice');
    });

    test('studio tap routes to studioSearch when configured', () {
      bool routed(Map<String, dynamic> cfg) => resolver.canRouteCreatorTag(
        sourceId: 'somevideo',
        tagName: 'Studio A',
        tagType: 'studio',
        rawConfig: cfg,
      );
      expect(
        resolver
            .resolve(
              sourceId: 'somevideo',
              tagName: 'Studio A',
              tagType: 'studio',
              rawConfig: {
                'scraper': {
                  'urlPatterns': {
                    'studioSearch': {'url': '/studio/{tag}/'},
                  },
                },
              },
            )
            .query,
        'studio:studio-a',
      );
      expect(
        routed({
          'scraper': {
            'urlPatterns': {
              'studioSearch': {
                'url': '/studio/{tag}/',
                'list': {'container': 'div'},
              },
            },
          },
        }),
        isTrue,
      );
      // URL-only pattern (no list block): the browse adapter rejects
      // it, so the creator must not be marked tappable.
      expect(
        routed({
          'scraper': {
            'urlPatterns': {
              'studioSearch': {'url': '/studio/{tag}/'},
            },
          },
        }),
        isFalse,
      );
      // Empty URL template likewise.
      expect(
        routed({
          'scraper': {
            'urlPatterns': {
              'studioSearch': {
                'url': '',
                'list': {'container': 'div'},
              },
            },
          },
        }),
        isFalse,
      );
      // No studioSearch pattern: unrouted (info pill, never a tap).
      expect(
        routed({
          'scraper': {
            'urlPatterns': {
              'genreSearch': {'url': '/genre/{tag}/'},
            },
          },
        }),
        isFalse,
      );
      // REST-primary: scraper pattern cannot be honored.
      expect(
        routed({
          'api': {'enabled': true},
          'scraper': {
            'urlPatterns': {
              'studioSearch': {'url': '/studio/{tag}/'},
            },
          },
        }),
        isFalse,
      );
      // Malformed pattern (non-string tagTransform) counts as absent.
      expect(
        routed({
          'scraper': {
            'urlPatterns': {
              'studioSearch': {'url': '/studio/{tag}/', 'tagTransform': 42},
            },
          },
        }),
        isFalse,
      );
      // Explicit raw mapping alone is NOT routable for a generic
      // scraper source: raw dispatch still needs a usable selected
      // search pattern. With one present it routes.
      expect(
        resolver.canRouteCreatorTag(
          sourceId: 'somevideo',
          tagName: 'Studio A',
          tagType: 'studio',
          rawConfig: {
            'navigation': {
              'tagQueryMapping': {
                'studio': {'mode': 'rawParam', 'param': 'studio_id'},
              },
            },
          },
        ),
        isFalse,
      );
      expect(
        resolver.canRouteCreatorTag(
          sourceId: 'somevideo',
          tagName: 'Studio A',
          tagType: 'studio',
          rawConfig: {
            'navigation': {
              'tagQueryMapping': {
                'studio': {'mode': 'rawParam', 'param': 'studio_id'},
              },
            },
            'scraper': {
              'urlPatterns': {
                'search': {
                  'url': '/search?q={query}',
                  'list': {'container': 'div'},
                },
              },
            },
          },
        ),
        isTrue,
      );
      // REST-primary raw mapping (Iwara-style artist archive):
      // raw params dispatch to the REST adapter allGalleries/search
      // endpoints without any scraper pattern.
      expect(
        resolver.canRouteCreatorTag(
          sourceId: 'iwaraai',
          tagName: 'Some Artist',
          tagId: 'abc-123',
          tagType: 'artist',
          rawConfig: {
            'api': {
              'enabled': true,
              'endpoints': {
                'search': '/videos?q={query}',
                'allGalleries': '/videos?user={user}&type=videos',
              },
            },
            'navigation': {
              'tagQueryMapping': {
                'artist': {
                  'mode': 'rawParam',
                  'param': 'user',
                  'valueSource': 'tagId',
                },
              },
            },
          },
        ),
        isTrue,
      );
      // REST allGalleries alone never routes a raw creator query
      // (adapter returns before raw processing without `search`);
      // an object-shaped search endpoint ({path}) does.
      expect(
        resolver.canRouteCreatorTag(
          sourceId: 'iwaraai',
          tagName: 'Some Artist',
          tagId: 'abc-123',
          tagType: 'artist',
          rawConfig: {
            'api': {
              'enabled': true,
              'endpoints': {'allGalleries': '/videos?user={user}&type=videos'},
            },
            'navigation': {
              'tagQueryMapping': {
                'artist': {
                  'mode': 'rawParam',
                  'param': 'user',
                  'valueSource': 'tagId',
                },
              },
            },
          },
        ),
        isFalse,
      );
      expect(
        resolver.canRouteCreatorTag(
          sourceId: 'iwaraai',
          tagName: 'Some Artist',
          tagId: 'abc-123',
          tagType: 'artist',
          rawConfig: {
            'api': {
              'enabled': true,
              'endpoints': {
                'search': {'path': '/videos'},
              },
            },
            'navigation': {
              'tagQueryMapping': {
                'artist': {
                  'mode': 'rawParam',
                  'param': 'user',
                  'valueSource': 'tagId',
                },
              },
            },
          },
        ),
        isTrue,
      );
      // POST-only selected pattern without a list still rejects in
      // _searchRawPost; with a usable list it routes. A marker
      // postForm map alone never routes.
      Map<String, dynamic> rawMappingWithSearch(Map<String, dynamic> pat) => {
        'navigation': {
          'tagQueryMapping': {
            'studio': {'mode': 'rawParam', 'param': 'studio_id'},
          },
        },
        'scraper': {
          'urlPatterns': {'search': pat},
        },
      };
      expect(
        resolver.canRouteCreatorTag(
          sourceId: 'somevideo',
          tagName: 'Studio A',
          tagType: 'studio',
          rawConfig: rawMappingWithSearch({
            'url': '/search/',
            'method': 'post',
            'form': {'q': 'input[name=q]'},
          }),
        ),
        isFalse,
      );
      expect(
        resolver.canRouteCreatorTag(
          sourceId: 'somevideo',
          tagName: 'Studio A',
          tagType: 'studio',
          rawConfig: rawMappingWithSearch({
            'url': '/search/',
            'method': 'post',
            'form': {'q': 'input[name=q]'},
            'list': {'container': 'div'},
          }),
        ),
        isTrue,
      );
      expect(
        resolver.canRouteCreatorTag(
          sourceId: 'somevideo',
          tagName: 'Studio A',
          tagType: 'studio',
          rawConfig: rawMappingWithSearch({
            'url': '/search/',
            'postForm': {'anything': true},
          }),
        ),
        isFalse,
      );
      // Typed-prefix browse has no POST bypass: list still required.
      expect(
        routed({
          'scraper': {
            'urlPatterns': {
              'studioSearch': {
                'url': '/studio/{tag}/',
                'method': 'post',
                'form': {'q': 'input[name=q]'},
              },
            },
          },
        }),
        isFalse,
      );
      // Marker-empty list block parses nothing in the adapter.
      expect(
        routed({
          'scraper': {
            'urlPatterns': {
              'studioSearch': {'url': '/studio/{tag}/', 'list': {}},
            },
          },
        }),
        isFalse,
      );
    });

    test('hanime studio tap routes via the studio: adapter prefix', () {
      final resolved = resolver.resolve(
        sourceId: 'hanime',
        tagName: 'NuTech Digital',
        tagType: 'studio',
      );
      expect(resolved.query, 'studio:NuTech Digital');
      expect(resolved.explicitMappingFailed, isFalse);
      expect(
        resolver.canRouteCreatorTag(
          sourceId: 'hanime',
          tagName: 'NuTech Digital',
          tagType: 'studio',
        ),
        isTrue,
      );
      // Only studio is adapter-inherent for hanime.
      expect(
        resolver.canRouteCreatorTag(
          sourceId: 'hanime',
          tagName: 'Some Author',
          tagType: 'author',
        ),
        isFalse,
      );
      // Non-hanime sources keep the pattern-gated behavior.
      expect(
        resolver.canRouteCreatorTag(
          sourceId: 'somevideo',
          tagName: 'NuTech Digital',
          tagType: 'studio',
        ),
        isFalse,
      );
    });

    test('ehentai uploader regression keeps raw f_search query', () {
      final result = resolver.resolve(
        sourceId: 'ehentai',
        tagName: 'alice',
        tagType: 'uploader',
      );
      expect(result.explicitMappingFailed, isFalse);
      expect(result.query, 'raw:f_search=uploader:alice');
    });

    test('builds SpyFakku artist query with explicit namespace', () {
      final result = resolver.resolve(
        sourceId: 'spyfakku',
        tagName: 'Aka',
        tagType: 'artist',
        rawConfig: {
          'navigation': {
            'tagQueryMapping': {
              'artist': {
                'mode': 'rawParam',
                'param': 'q',
                'valueSource': 'tagName',
                'valuePrefix': 'artist:"',
                'valueSuffix': '"',
              },
            },
          },
        },
      );

      expect(result.explicitMappingFailed, isFalse);
      expect(result.query, 'raw:q=artist:"Aka"');
    });

    test('builds SpyFakku multi-word tag query with quotes preserved', () {
      final result = resolver.resolve(
        sourceId: 'spyfakku',
        tagName: 'Mating Press',
        tagType: 'tag',
        rawConfig: {
          'navigation': {
            'tagQueryMapping': {
              'tag': {
                'mode': 'rawParam',
                'param': 'q',
                'valueSource': 'tagName',
                'valuePrefix': 'tag:"',
                'valueSuffix': '"',
              },
            },
          },
        },
      );

      expect(result.explicitMappingFailed, isFalse);
      expect(result.query, 'raw:q=tag:"Mating Press"');
    });

    test('mode:name returns type-prefixed query for tag', () {
      final result = resolver.resolve(
        sourceId: 'manhwaread',
        tagName: 'Facial',
        tagType: 'tag',
        rawConfig: {
          'navigation': {
            'tagQueryMapping': {
              'tag': {'mode': 'name'},
              'author': {'mode': 'name'},
              'artist': {'mode': 'name'},
              'publisher': {'mode': 'name'},
            },
          },
        },
      );

      expect(result.explicitMappingFailed, isFalse);
      expect(result.query, 'tag:Facial');
    });

    test('mode:name returns type-prefixed query for author', () {
      final result = resolver.resolve(
        sourceId: 'manhwaread',
        tagName: 'Hwalhwasan',
        tagType: 'author',
        rawConfig: {
          'navigation': {
            'tagQueryMapping': {
              'tag': {'mode': 'name'},
              'author': {'mode': 'name'},
              'artist': {'mode': 'name'},
              'publisher': {'mode': 'name'},
            },
          },
        },
      );

      expect(result.explicitMappingFailed, isFalse);
      expect(result.query, 'author:Hwalhwasan');
    });

    test('mode:name returns type-prefixed query for artist', () {
      final result = resolver.resolve(
        sourceId: 'manhwaread',
        tagName: 'Andrew',
        tagType: 'artist',
        rawConfig: {
          'navigation': {
            'tagQueryMapping': {
              'tag': {'mode': 'name'},
              'author': {'mode': 'name'},
              'artist': {'mode': 'name'},
              'publisher': {'mode': 'name'},
            },
          },
        },
      );

      expect(result.explicitMappingFailed, isFalse);
      expect(result.query, 'artist:Andrew');
    });

    test('mode:name returns type-prefixed query for publisher', () {
      final result = resolver.resolve(
        sourceId: 'manhwaread',
        tagName: 'DAYcomics',
        tagType: 'publisher',
        rawConfig: {
          'navigation': {
            'tagQueryMapping': {
              'tag': {'mode': 'name'},
              'author': {'mode': 'name'},
              'artist': {'mode': 'name'},
              'publisher': {'mode': 'name'},
            },
          },
        },
      );

      expect(result.explicitMappingFailed, isFalse);
      expect(result.query, 'publisher:DAYcomics');
    });

    test('mode:name with genre type falls back to genreQueryPrefix', () {
      final result = resolver.resolve(
        sourceId: 'manhwaread',
        tagName: 'Drama',
        tagType: 'genre',
        rawConfig: {
          'scraper': {
            'urlPatterns': {
              'genreSearch': {'url': '/genre/{tag}'},
            },
          },
          'navigation': {
            'tagQueryMapping': {
              'tag': {'mode': 'name'},
              'author': {'mode': 'name'},
            },
            'genreQueryPrefix': 'genre:',
            'genreTagType': 'genre',
          },
        },
      );

      expect(result.explicitMappingFailed, isFalse);
      expect(result.query, 'genre:drama');
    });
  });

  // Guards the config <-> resolver <-> adapter contract for the encrypted
  // doujin.desu.xxx source: tag taps must become taxonomy requests, not a
  // free-text `search=` that returns 1 unrelated row.
  group('doujindesuxxx real config', () {
    const resolver = DetailTagQueryResolver();
    late Map<String, dynamic> rawConfig;

    setUpAll(() async {
      rawConfig = await loadExtConfigMap('doujindesuxxx-config.json');
    });

    test('genre tag routes to the genres taxonomy', () {
      final result = resolver.resolve(
        sourceId: 'doujindesuxxx',
        tagName: 'Sole Male',
        tagId: 'sole-male',
        tagType: 'genre',
        rawConfig: rawConfig,
      );

      expect(result.explicitMappingFailed, isFalse);
      expect(result.query, 'raw:taxonomy_genre=sole male');
    });

    test('genre tag without a slug still routes (never emits the "0" id)', () {
      final result = resolver.resolve(
        sourceId: 'doujindesuxxx',
        tagName: 'Sole Male',
        tagId: '0',
        tagType: 'genre',
        rawConfig: rawConfig,
      );

      expect(result.query, 'raw:taxonomy_genre=sole male');
      expect(result.query, isNot(contains('=0')));
    });

    test('artist tag routes to the authors taxonomy using the name', () {
      final result = resolver.resolve(
        sourceId: 'doujindesuxxx',
        tagName: 'Negita Shio',
        tagId: '0',
        tagType: 'artist',
        rawConfig: rawConfig,
      );

      expect(result.query, 'raw:taxonomy_author=negita shio');
    });

    test('group tag routes to the groups taxonomy', () {
      final result = resolver.resolve(
        sourceId: 'doujindesuxxx',
        tagName: 'Deppatsu Shinkoo',
        tagId: '0',
        tagType: 'group',
        rawConfig: rawConfig,
      );

      expect(result.query, 'raw:taxonomy_group=deppatsu shinkoo');
    });

    test('character/parody keep a type-prefixed free-text query', () {
      expect(
        resolver
            .resolve(
              sourceId: 'doujindesuxxx',
              tagName: 'Rin',
              tagId: '0',
              tagType: 'character',
              rawConfig: rawConfig,
            )
            .query,
        'character:Rin',
      );
      expect(
        resolver
            .resolve(
              sourceId: 'doujindesuxxx',
              tagName: 'Original',
              tagId: '0',
              tagType: 'parody',
              rawConfig: rawConfig,
            )
            .query,
        'parody:Original',
      );
    });

    test('genres dataSource reads the decrypted top-level array by slug', () {
      final dataSources =
          ((rawConfig['searchForm'] as Map)['dataSources'] as Map);
      final genres = dataSources['genres'] as Map;

      expect(genres['endpoint'], '/api/genres?limit=1000');
      expect(genres['itemsPath'], '');
      expect(genres['valuePath'], 'slug');
      expect(genres['labelPath'], 'name');
      expect(genres['decrypt'], 'doujindesuxxx');
    });
  });
}
