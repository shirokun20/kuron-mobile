import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/src/readers/subtitle_url_filter.dart';
import 'package:test/test.dart';

void main() {
  group('SubtitleUrlFilter (Dart port of SubtitleUrlFilter.kt)', () {
    const rejected = [
      'sprite.vtt',
      'https://cdn.example.com/subtitles/sprite.vtt',
      'https://cdn.example.com/media/thumbnails.vtt',
      'https://cdn.example.com/media/thumbnail.vtt',
      'https://cdn.example.com/media/thumb.vtt',
      'https://cdn.example.com/media/preview.vtt',
      'https://cdn.example.com/media/storyboard.vtt',
      'https://cdn.example.com/media/poster.vtt',
      'https://cdn.example.com/subtitles/en.vtt#xywh=300,0,100,56',
      'https://cdn.example.com/subtitles/en.vtt?xywh=300,0,100,56',
      'https://cdn.example.com/subtitles/sprite_en.vtt?xywh=1',
    ];
    const accepted = [
      '/subs/en.vtt',
      '/captions/id.srt',
      '/track/jp.ass',
      '/subtitles/eng.vtt?token=abc',
      'https://cdn.example.com/subtitles/english.vtt',
      'https://cdn.example.com/caption.vtt',
      'https://cdn.example.com/subtitles/preview-eng.vtt',
      'https://cdn.example.com/the-preview-never-ends.vtt',
    ];

    test('rejects sprite thumbnail preview and storyboard tracks', () {
      for (final url in rejected) {
        expect(
          SubtitleUrlFilter.isThumbnailSpriteSubtitleUrl(url),
          isTrue,
          reason: url,
        );
        expect(
          SubtitleUrlFilter.isDialogueSubtitleUrl(url),
          isFalse,
          reason: url,
        );
      }
    });

    test('accepts legitimate dialogue urls case-insensitively', () {
      for (final url in accepted) {
        expect(
          SubtitleUrlFilter.isThumbnailSpriteSubtitleUrl(url),
          isFalse,
          reason: url,
        );
      }
      expect(
        SubtitleUrlFilter.isThumbnailSpriteSubtitleUrl('https://x/SPRITES.VTT'),
        isTrue,
      );
      expect(
        SubtitleUrlFilter.isDialogueSubtitleUrl('https://x/EN.VTT'),
        isTrue,
      );
    });

    test('extensionless sniff tracks survive dropSprites only', () {
      const tracks = [
        VideoSubtitleTrack(url: 'https://cdn.example.com/subs/en'),
        VideoSubtitleTrack(url: 'https://cdn.example.com/subs/sprite.vtt'),
        VideoSubtitleTrack(url: 'https://cdn.example.com/subs/id.srt'),
      ];
      expect(SubtitleUrlFilter.dropSprites(tracks).map((t) => t.url), [
        'https://cdn.example.com/subs/en',
        'https://cdn.example.com/subs/id.srt',
      ]);
      expect(
        SubtitleUrlFilter.isDialogueSubtitleUrl(
          'https://cdn.example.com/subs/en',
        ),
        isFalse,
      );
      expect(
        SubtitleUrlFilter.isDialogueSubtitleUrl(
          'https://cdn.example.com/subs/id.srt?token=x',
        ),
        isTrue,
      );
      expect(
        SubtitleUrlFilter.isDialogueSubtitleUrl(
          'https://cdn.example.com/subs/notes.txt',
        ),
        isFalse,
      );
    });
  });
}
