import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nhasixapp/presentation/reader/reader_screen.dart';
import 'package:nhasixapp/presentation/widgets/extended_image_reader_widget.dart';

void main() {
  group('resolveReaderDecodeWidth factors', () {
    test('normal pages decode at full display width', () {
      expect(
        ExtendedImageReaderWidget.resolveReaderDecodeWidth(
          logicalWidth: 400,
          devicePixelRatio: 3,
          heavy: false,
          animated: false,
        ),
        1200,
      );
    });

    test('non-heavy animated pages stay full width (render fast path)', () {
      expect(
        ExtendedImageReaderWidget.resolveReaderDecodeWidth(
          logicalWidth: 400,
          devicePixelRatio: 3,
          heavy: false,
          animated: true,
        ),
        1200,
      );
    });

    test('heavy static pages decode at 75%', () {
      expect(
        ExtendedImageReaderWidget.resolveReaderDecodeWidth(
          logicalWidth: 400,
          devicePixelRatio: 3,
          heavy: true,
          animated: false,
        ),
        900,
      );
    });

    test('heavy animated pages decode at 40%', () {
      expect(
        ExtendedImageReaderWidget.resolveReaderDecodeWidth(
          logicalWidth: 400,
          devicePixelRatio: 3,
          heavy: true,
          animated: true,
        ),
        480,
      );
    });
  });

  group('warm-vs-render key parity', () {
    test('rotated hitomi hosts share one disk cache key', () {
      const a = 'https://w1.gold-usergeneratedcontent.net/a/b.jpg';
      const b = 'https://a3.gold-usergeneratedcontent.net/a/b.jpg';
      expect(
        ExtendedImageReaderWidget.stableReaderCacheKey(a),
        ExtendedImageReaderWidget.stableReaderCacheKey(b),
      );
    });

    test('pipe suffix and fragment do not fork the cache key', () {
      const base = 'https://cdn.example.com/a/b.jpg?x=1';
      expect(
        ExtendedImageReaderWidget.stableReaderCacheKey(
          '$base|https://fallback.example.com/c.jpg',
        ),
        ExtendedImageReaderWidget.stableReaderCacheKey(base),
      );
      expect(
        ExtendedImageReaderWidget.stableReaderCacheKey('$base#frag'),
        ExtendedImageReaderWidget.stableReaderCacheKey(base),
      );
    });

    test('warm animated hint matches the render helper', () {
      const urls = [
        'https://cdn.example.com/p/1.jpg',
        'https://cdn.example.com/p/2.webp',
        'https://cdn.example.com/p/3.avif',
      ];
      for (final url in urls) {
        for (final heavy in [false, true]) {
          expect(
            ExtendedImageReaderWidget.isLikelyAnimatedReaderUrl(
              url,
              isHeavy: heavy,
            ),
            ExtendedImageReaderWidget.isLikelyAnimatedWebPForTesting(
              url: url,
              isHeavy: heavy,
            ),
          );
        }
      }
    });

    test('plain jpg is never animated; heavy webp is', () {
      expect(
        ExtendedImageReaderWidget.isLikelyAnimatedReaderUrl(
          'https://cdn.example.com/p/1.jpg',
          isHeavy: true,
        ),
        isFalse,
      );
      expect(
        ExtendedImageReaderWidget.isLikelyAnimatedReaderUrl(
          'https://cdn.example.com/p/2.webp',
          isHeavy: true,
        ),
        isTrue,
      );
      expect(
        ExtendedImageReaderWidget.isLikelyAnimatedReaderUrl(
          'https://cdn.example.com/p/2.webp',
          isHeavy: false,
        ),
        isFalse,
      );
    });
  });

  group('sparse 2000-page eviction', () {
    const contentId = 'evict-content';
    const totalPages = 2000;
    const currentPage = 1000;

    int estimate(Map<int, int> heights, int page) => heights[page] ?? 0;

    void registerSparse(Map<int, int> heights) {
      ExtendedImageReaderWidget.clearMemoryKeysForTesting();
      var i = 0;
      for (final page in heights.keys) {
        ExtendedImageReaderWidget.registerMemoryKeyForTesting((
          contentId,
          page,
          'https://cdn.example.com/p/$page.jpg',
        ), MemoryImage(Uint8List.fromList([i++ & 0xFF])));
      }
    }

    tearDown(ExtendedImageReaderWidget.clearMemoryKeysForTesting);

    test('order is farthest-first over registered keys only', () {
      final heights = <int, int>{
        1: 1000, // far (dist 999)
        2000: 1000, // farthest (dist 1000) — must come first
        500: 1000,
        995: 1000, // inside keep window — skipped
        1005: 1000, // inside keep window — skipped
        1000: 1000, // current page — skipped
        1500: 0, // zero-byte/unrendered — skipped
        2100: 1000, // out of range — skipped
      };
      registerSparse(heights);

      final order = ExtendedImageReaderWidget.farthestEvictionOrderForTesting(
        registeredKeys: [
          for (var p = 1; p <= totalPages; p++)
            if (heights.containsKey(p))
              (contentId, p, 'https://cdn.example.com/p/$p.jpg'),
          (contentId, 2100, 'https://cdn.example.com/p/2100.jpg'),
          ('other-content', 1, 'https://cdn.example.com/p/1.jpg'),
          (contentId, 995, 'https://cdn.example.com/p/995.jpg'),
        ],
        contentId: contentId,
        currentPage: currentPage,
        keepRadius: ExtendedImageReaderWidget.scrollBackKeepRadiusPages,
        totalPages: totalPages,
        estimateBytes: (page) => estimate(heights, page),
      );

      final pages = [for (final k in order) k.$2];
      // 2000 (dist 1000) before 1 (dist 999) before 500 (dist 500).
      expect(pages, containsAllInOrder([2000, 1, 500]));
      expect(pages, isNot(contains(995)));
      expect(pages, isNot(contains(1005)));
      expect(pages, isNot(contains(1000)));
      expect(pages, isNot(contains(1500)));
      expect(pages, isNot(contains(2100)));
    });

    test('misses charge nothing toward the budget', () {
      registerSparse({100: 1000});
      // Nothing registered for content 'missing': every lookup is a miss.
      final freed = ExtendedImageReaderWidget.evictFarthestPages(
        contentId: 'missing',
        currentPage: currentPage,
        keepRadius: ExtendedImageReaderWidget.scrollBackKeepRadiusPages,
        totalPages: totalPages,
        maxBytesToFree: 8000,
        estimateBytes: (_) => 1000,
        evictOne: (_) => false,
      );
      expect(freed, 0);
      expect(ExtendedImageReaderWidget.memoryKeyCountForTesting, 1);
    });

    test('only true evictions reduce the estimate', () {
      final heights = {100: 3000, 200: 3000, 300: 3000, 1900: 3000};
      registerSparse(heights);
      final evicted = <int>[];
      final freed = ExtendedImageReaderWidget.evictFarthestPages(
        contentId: contentId,
        currentPage: currentPage,
        keepRadius: ExtendedImageReaderWidget.scrollBackKeepRadiusPages,
        totalPages: totalPages,
        // Two pages (6000) cover the 5000 target; the fake miss on
        // page 200 must not count.
        maxBytesToFree: 5000,
        estimateBytes: (page) => estimate(heights, page),
        evictOne: (key) {
          if (key.$2 == 200) return false; // miss: no charge
          evicted.add(key.$2);
          return true;
        },
      );
      expect(freed, 6000);
      // Farthest first: 100 (dist 900) and 1900 (dist 900) before 300.
      expect(evicted, containsAll([100, 1900]));
      expect(evicted, isNot(contains(200)));
    });

    test('non-positive target frees nothing without touching keys', () {
      registerSparse({100: 3000});
      var calls = 0;
      final freed = ExtendedImageReaderWidget.evictFarthestPages(
        contentId: contentId,
        currentPage: currentPage,
        keepRadius: ExtendedImageReaderWidget.scrollBackKeepRadiusPages,
        totalPages: totalPages,
        maxBytesToFree: 0,
        estimateBytes: (_) => 3000,
        evictOne: (_) {
          calls++;
          return true;
        },
      );
      expect(freed, 0);
      expect(calls, 0);
    });

    test('unregistered key eviction is a miss without binding', () {
      expect(
        ExtendedImageReaderWidget.evictPageMemoryImage((
          'never-rendered',
          1999,
          'https://cdn.example.com/p/1999.jpg',
        )),
        isFalse,
      );
    });
  });

  group('keep radius policy', () {
    test('normal window uses the wide radius', () {
      expect(
        ReaderScreen.resolveKeepRadius(
          isHeavySource: false,
          hasOversizedImage: false,
          isMemoryTight: false,
        ),
        ExtendedImageReaderWidget.scrollBackKeepRadiusPages,
      );
    });

    test('heavy, oversized, or tight memory collapses to the tight radius', () {
      for (final args in [
        (isHeavySource: true, hasOversizedImage: false, isMemoryTight: false),
        (isHeavySource: false, hasOversizedImage: true, isMemoryTight: false),
        (isHeavySource: false, hasOversizedImage: false, isMemoryTight: true),
      ]) {
        expect(
          ReaderScreen.resolveKeepRadius(
            isHeavySource: args.isHeavySource,
            hasOversizedImage: args.hasOversizedImage,
            isMemoryTight: args.isMemoryTight,
          ),
          ExtendedImageReaderWidget.tightKeepRadiusPages,
        );
      }
    });
  });
}
