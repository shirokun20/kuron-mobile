import 'package:kuron_core/kuron_core.dart';
import 'package:test/test.dart';

void main() {
  group('ChapterData.textPageUrl & isTextChapter', () {
    test(
      'text-only chapter sets isTextChapter and never impersonates video',
      () {
        const chapter = ChapterData(
          images: [],
          textPageUrl: 'https://reader.example/novel-ch-1/',
          prevChapterId: 'novel-ch-0',
          nextChapterId: 'novel-ch-2',
        );

        expect(chapter.isTextChapter, isTrue);
        expect(chapter.hasVideo, isFalse);
        expect(chapter.videoCount, 0);
        expect(chapter.effectiveVideoSources, isEmpty);
        expect(chapter.fallbackPageUrl, isNull);
        expect(chapter.prevChapterId, 'novel-ch-0');
        expect(chapter.nextChapterId, 'novel-ch-2');
      },
    );

    test('real images override textPageUrl so comic chapters stay native', () {
      const chapter = ChapterData(
        images: ['https://cdn.example/1.jpg'],
        textPageUrl: 'https://reader.example/comic-ch-1/',
      );

      expect(chapter.isTextChapter, isFalse);
    });

    test('video stream overrides textPageUrl', () {
      const chapter = ChapterData(
        images: [],
        videoUrls: ['https://cdn.example/stream.m3u8'],
        textPageUrl: 'https://reader.example/video-ch-1/',
      );

      expect(chapter.hasVideo, isTrue);
      expect(chapter.isTextChapter, isFalse);
    });

    test('blank or null textPageUrl is not a text chapter', () {
      const blank = ChapterData(images: [], textPageUrl: '   ');
      const absent = ChapterData(images: []);

      expect(blank.isTextChapter, isFalse);
      expect(absent.isTextChapter, isFalse);
    });

    test('textPageUrl participates in value equality', () {
      const a = ChapterData(
        images: [],
        textPageUrl: 'https://reader.example/ch-1/',
      );
      const b = ChapterData(
        images: [],
        textPageUrl: 'https://reader.example/ch-1/',
      );
      const c = ChapterData(
        images: [],
        textPageUrl: 'https://reader.example/ch-2/',
      );

      expect(a, equals(b));
      expect(a, isNot(equals(c)));
    });
  });
}
