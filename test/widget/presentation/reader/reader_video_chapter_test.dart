// Issue #68 — reader branch selection for a video/HLS chapter.
//
// Playback opens in the platform WebView (`KuronNative.openWebView` → Custom
// Tabs), so there is no platform view to stand up here and the widget test
// binding needs no WebView implementation. What is worth locking down is the
// *decision* — the reader swaps the image pager for [ReaderVideoChapter] only
// when the chapter has no pages at all, keeps paging images otherwise, and
// shows a poster card until the reader taps play.
import 'package:material_ui/material_ui.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:nhasixapp/core/utils/storage_settings.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/reader/reader_video_chapter.dart'
    show
        ReaderVideoStrip,
        VideoPosterCard,
        canSaveVideoSource,
        isDirectFileStream,
        isMagnetStream,
        isVideoChapter,
        sourcePickerButtonKey,
        videoFileName;

Widget _app(Widget child) => MaterialApp(
  localizationsDelegates: const [
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: child),
);

void main() {
  testWidgets('saves and cancels a direct HLS playlist in the strip', (
    tester,
  ) async {
    const chapter = ChapterData(
      images: [],
      videoSources: [
        VideoStreamSource(
          id: 'hls',
          label: 'Server',
          url: 'https://example.com/extensionless',
          kind: VideoStreamKind.hls,
          referer: 'https://example.com/watch',
          headers: {'User-Agent': 'test'},
        ),
      ],
    );
    const channel = MethodChannel('kuron_native');
    final messenger = tester.binding.defaultBinaryMessenger;
    final starts = <Map<dynamic, dynamic>>[];
    String? cancelled;
    StorageSettings.setCustomRootForTesting(null);
    addTearDown(StorageSettings.resetCacheForTesting);
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getHlsDownloadEnvironment':
          return {'tempBytes': 1000, 'outputBytes': 1000};
        case 'fetchHlsPlaylist':
          return {
            'url': 'https://cdn.example.com/video.m3u8',
            'playlist': '#EXTM3U\n#EXTINF:10,\nclip.ts\n#EXT-X-ENDLIST',
          };
        case 'startHlsDownload':
          starts.add(call.arguments as Map<dynamic, dynamic>);
          return 'hls_1';
        case 'getDownloadStatus':
          return {'status': cancelled == null ? 'running' : 'cancelled'};
        case 'cancelHlsDownload':
          cancelled = call.arguments['downloadId'] as String;
          return true;
      }
      throw StateError('Unexpected method');
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(_app(const ReaderVideoStrip(chapterData: chapter)));
    await tester.tap(find.byTooltip('Save video'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 7));
    expect(starts, hasLength(1));
    expect(
      starts.single,
      containsPair('url', 'https://cdn.example.com/video.m3u8'),
    );
    expect(starts.single, containsPair('fileName', 'video.mp4'));
    expect(starts.single, containsPair('headers', {'User-Agent': 'test'}));
    expect(find.text('Download quality'), findsNothing);
    await tester.tap(find.byTooltip('Cancel Download'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(cancelled, 'hls_1');
  });

  group('isVideoChapter()', () {
    test('is false for a normal image chapter', () {
      expect(
        isVideoChapter(
          const ChapterData(images: ['https://cdn.example.com/p/001.jpg']),
        ),
        isFalse,
      );
    });

    test('is false when there is no chapter data at all', () {
      expect(isVideoChapter(null), isFalse);
    });

    test('is true when the chapter carries an HLS stream', () {
      expect(
        isVideoChapter(
          const ChapterData(
            images: [],
            videoUrls: ['https://cdn.example.com/hls/master.m3u8'],
          ),
        ),
        isTrue,
      );
    });

    // videoUrls is harvested by a page-wide regex, so an ad embed or a "watch
    // the adaptation" teaser tags a chapter that has plenty of real pages.
    // Swapping the pager on that signal dropped every page of a 60-page
    // chapter — the reader showed a play card instead.
    test('is false for a chapter with both images and a stray stream', () {
      expect(
        isVideoChapter(
          const ChapterData(
            images: [
              'https://cdn.example.com/p/001.jpg',
              'https://cdn.example.com/p/002.jpg',
            ],
            videoUrls: ['https://ads.example.com/promo.mp4'],
          ),
        ),
        isFalse,
        reason: 'real pages must win over a page-wide video match',
      );
    });

    test('is false for a long chapter with one stream among many pages', () {
      expect(
        isVideoChapter(
          ChapterData(
            images: [
              for (var i = 1; i <= 60; i++) 'https://cdn.example.com/$i.jpg',
            ],
            videoUrls: const ['https://cdn.example.com/hls/master.m3u8'],
          ),
        ),
        isFalse,
      );
    });
  });

  group('poster card precedes playback', () {
    testWidgets('renders a play affordance, not a player, before a tap', (
      tester,
    ) async {
      var tapped = false;
      await tester.pumpWidget(
        _app(
          VideoPosterCard(streamCount: 2, onPlay: () async => tapped = true),
        ),
      );

      expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
      expect(find.text('Play video'), findsOneWidget);
      expect(find.text('2 streams available'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.play_arrow_rounded));
      expect(tapped, isTrue);
    });

    testWidgets('hides the stream count for a single-stream chapter', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(const VideoPosterCard(streamCount: 1, onPlay: _noop)),
      );
      expect(find.text('Play video'), findsOneWidget);
      expect(find.textContaining('streams available'), findsNothing);
    });

    testWidgets('shows the chapter title when one is supplied', (tester) async {
      await tester.pumpWidget(
        _app(
          const VideoPosterCard(
            streamCount: 1,
            onPlay: _noop,
            title: 'Episode 12 — The Arrival',
          ),
        ),
      );
      expect(find.text('Episode 12 — The Arrival'), findsOneWidget);
    });

    testWidgets('omits the title row for a blank title', (tester) async {
      await tester.pumpWidget(
        _app(
          const VideoPosterCard(streamCount: 1, onPlay: _noop, title: '   '),
        ),
      );
      expect(find.text('Play video'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('offers Save only when a file can actually be saved', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(const VideoPosterCard(streamCount: 1, onPlay: _noop)),
      );
      expect(
        find.byIcon(Icons.download_rounded),
        findsNothing,
        reason: 'nothing to offer without a downloadable file',
      );

      var saved = false;
      await tester.pumpWidget(
        _app(
          VideoPosterCard(
            streamCount: 1,
            onPlay: _noop,
            onSave: () async => saved = true,
          ),
        ),
      );
      expect(find.byIcon(Icons.download_rounded), findsOneWidget);
      expect(find.text('Save video'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.download_rounded));
      expect(saved, isTrue);
    });
  });

  group('play strip for a chapter that has pages AND a stream', () {
    // The pager stays the reader; the stream is one compact tap above it.
    testWidgets('renders a play affordance with a single stream', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          const ReaderVideoStrip(
            chapterData: ChapterData(
              images: ['https://cdn.example.com/p/001.jpg'],
              videoUrls: ['https://cdn.example.com/hls/master.m3u8'],
            ),
          ),
        ),
      );

      expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
      expect(find.text('Play video'), findsOneWidget);
      expect(
        find.textContaining('streams available'),
        findsNothing,
        reason: 'one stream needs no count',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows the stream count when there is more than one', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          const ReaderVideoStrip(
            chapterData: ChapterData(
              images: ['https://cdn.example.com/p/001.jpg'],
              videoUrls: [
                'https://cdn.example.com/hls/master.m3u8',
                'https://cdn.example.com/hls/alt.m3u8',
              ],
            ),
          ),
        ),
      );

      expect(find.text('2 streams available'), findsOneWidget);
    });
  });
  group('isDirectFileStream()', () {
    test('accepts a direct video file', () {
      expect(isDirectFileStream('https://cdn.example.com/clip.mp4'), isTrue);
      expect(isDirectFileStream('https://cdn.example.com/clip.WEBM'), isTrue);
    });

    test('survives a query string on the file', () {
      expect(
        isDirectFileStream('https://cdn.example.com/clip.mp4?token=abc'),
        isTrue,
      );
    });

    test('rejects an HLS playlist', () {
      expect(
        isDirectFileStream('https://cdn.example.com/hls/master.m3u8'),
        isFalse,
      );
    });

    test('rejects an embed page', () {
      expect(
        isDirectFileStream('https://cossora.stream/embed/c74c438d'),
        isFalse,
      );
    });

    test('accepts Iwara /view URLs naming the file via ?filename=', () {
      expect(
        isDirectFileStream(
          'https://acheron.iwara.tv/view?filename=abc_360.mp4&expires=1',
        ),
        isTrue,
      );
      expect(
        isDirectFileStream(
          'https://acheron.iwara.tv/view?filename=abc_Source.mp4&expires=1',
        ),
        isTrue,
      );
      expect(
        isDirectFileStream('https://acheron.iwara.tv/view?hash=h&expires=1'),
        isFalse,
      );
    });
  });

  group('canSaveVideoSource() Iwara /view', () {
    test('accepts signed /view?filename= Source streams for download', () {
      const source = VideoStreamSource(
        id: 'iwara-360',
        label: '360',
        url: 'https://acheron.iwara.tv/view?filename=abc_360.mp4&expires=1796831517',
        kind: VideoStreamKind.progressive,
      );
      expect(canSaveVideoSource(source), isTrue);
    });

    test('rejects extensionless /view URLs without a video filename', () {
      const source = VideoStreamSource(
        id: 'iwara-view',
        label: '360',
        url: 'https://acheron.iwara.tv/view?hash=h&expires=1',
        kind: VideoStreamKind.progressive,
      );
      expect(canSaveVideoSource(source), isFalse);
    });
  });

  group('videoFileName()', () {
    test('names the file after the chapter, not after the host', () {
      expect(
        videoFileName(
          title: 'Episode 12 - The Arrival',
          url: 'https://cdn.example.com/v/8891.mp4',
        ),
        'Episode 12 - The Arrival.mp4',
      );
    });

    test('strips characters a filesystem rejects', () {
      expect(
        videoFileName(
          title: 'A/B: "C" <D> | E',
          url: 'https://cdn.example.com/v/8891.mp4',
        ),
        'AB C D  E.mp4',
      );
    });

    test('falls back when the chapter has no usable title', () {
      expect(
        videoFileName(title: '  ', url: 'https://cdn.example.com/v/8891.mp4'),
        'video.mp4',
      );
    });

    test('keeps a long CJK title inside the filesystem limit', () {
      final name = videoFileName(
        title: '\u4e00' * 200,
        url: 'https://cdn.example.com/v/8891.mp4',
      );
      expect(name.length, lessThanOrEqualTo(64));
    });

    test('preserves trailing episode suffix when truncating long title', () {
      final name = videoFileName(
        title: 'Very Long Series Title That Exceeds Sixty Characters Easily - Episode 12',
        url: 'https://cdn.example.com/v/8891.mp4',
      );
      expect(name.length, lessThanOrEqualTo(64));
      expect(name, endsWith(' - Episode 12.mp4'));
    });

    test('derives the extension from ?filename= for Iwara /view URLs', () {
      expect(
        videoFileName(
          title: 'Episode 12',
          url: 'https://acheron.iwara.tv/view?filename=abc_Source.mp4&expires=1796831517',
        ),
        'Episode 12.mp4',
      );
    });

    test('falls back to mp4 for extensionless URLs without a filename', () {
      expect(
        videoFileName(
          title: 'Episode 12',
          url: 'https://acheron.iwara.tv/view?hash=h&expires=1',
        ),
        'Episode 12.mp4',
      );
    });
  });

  group('isMagnetStream()', () {
    const magnet = 'magnet:?xt=urn:btih:ABCDEF1234567890&dn=episode+12';

    test('accepts a sukebei-style magnet link', () {
      expect(isMagnetStream(magnet), isTrue);
    });

    test('tolerates case and surrounding whitespace', () {
      expect(isMagnetStream('  MAGNET:?xt=urn:btih:abc'), isTrue);
    });

    test('rejects playable and embed URLs', () {
      expect(isMagnetStream('https://cdn.example.com/clip.mp4'), isFalse);
      expect(
        isMagnetStream('https://cdn.example.com/hls/master.m3u8'),
        isFalse,
      );
      expect(isMagnetStream(''), isFalse);
    });
  });

  group('magnet handoff card', () {
    const magnet = 'magnet:?xt=urn:btih:ABCDEF1234567890&dn=episode+12';

    testWidgets('offers torrent handoff and copy instead of save', (
      tester,
    ) async {
      var copied = false;
      await tester.pumpWidget(
        _app(
          VideoPosterCard(
            streamCount: 1,
            onPlay: _noop,
            isMagnet: true,
            onCopyMagnet: () async => copied = true,
          ),
        ),
      );

      expect(find.text('Open in torrent app'), findsOneWidget);
      expect(find.text('Copy magnet'), findsOneWidget);
      expect(find.byIcon(Icons.copy_rounded), findsOneWidget);
      expect(find.text('Save video'), findsNothing);
      expect(find.byIcon(Icons.download_rounded), findsNothing);

      await tester.tap(find.text('Copy magnet'));
      expect(copied, isTrue);
    });

    testWidgets('hides copy when no copy action is supplied', (tester) async {
      await tester.pumpWidget(
        _app(const VideoPosterCard(streamCount: 1, onPlay: _noop)),
      );
      expect(find.text('Play video'), findsOneWidget);
      expect(find.text('Copy magnet'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('strip labels a magnet stream for the torrent app', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          const ReaderVideoStrip(
            chapterData: ChapterData(
              images: ['https://a/1.jpg'],
              videoUrls: [magnet],
            ),
          ),
        ),
      );

      expect(find.text('Open in torrent app'), findsOneWidget);
      expect(find.byIcon(Icons.copy_rounded), findsOneWidget);
      expect(find.byIcon(Icons.download_rounded), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'server labels live behind a Sources button, not an always-on chip row',
      (tester) async {
        await tester.pumpWidget(
          _app(
            const ReaderVideoStrip(
              chapterData: ChapterData(
                images: ['https://a/1.jpg'],
                videoSources: [
                  VideoStreamSource(
                    id: 'p6-720',
                    label: 'Server 6 - Audinifer',
                    url: 'https://audinifer.com/master.m3u8?token=secret123',
                    kind: VideoStreamKind.hls,
                    referer: 'https://audinifer.com/',
                  ),
                  VideoStreamSource(
                    id: 'p3-morencius',
                    label: 'Server 3 - Morencius',
                    url: 'https://morencius.com/master.m3u8?token=secret456',
                    kind: VideoStreamKind.hls,
                    referer: 'https://morencius.com/',
                  ),
                ],
              ),
            ),
          ),
        );

        // Issue #89: no server wall below the strip until the user asks for it.
        expect(find.byType(ChoiceChip), findsNothing);
        expect(find.text('Server 6 - Audinifer'), findsNothing);
        expect(find.byKey(sourcePickerButtonKey), findsOneWidget);

        await tester.tap(find.byKey(sourcePickerButtonKey));
        await tester.pumpAndSettle();

        expect(find.text('Server 6 - Audinifer'), findsOneWidget);
        expect(find.text('Server 3 - Morencius'), findsOneWidget);
        expect(
          find.textContaining('token=secret123'),
          findsNothing,
          reason: 'structured labels must not leak signed URLs',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('Sources sheet switches the selected server', (tester) async {
      await tester.pumpWidget(
        _app(
          const ReaderVideoStrip(
            chapterData: ChapterData(
              images: ['https://a/1.jpg'],
              videoSources: [
                VideoStreamSource(
                  id: 'a',
                  label: 'Server A',
                  url: 'https://a.example/master.m3u8',
                  kind: VideoStreamKind.hls,
                ),
                VideoStreamSource(
                  id: 'b',
                  label: 'Server B',
                  url: 'https://b.example/master.m3u8',
                  kind: VideoStreamKind.hls,
                ),
              ],
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(sourcePickerButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Server B'));
      await tester.pumpAndSettle();
      expect(find.byType(ListTile), findsNothing);

      // Reopen: the chosen server is now the checked one.
      await tester.tap(find.byKey(sourcePickerButtonKey));
      await tester.pumpAndSettle();
      final first = tester.widget<ListTile>(
        find.widgetWithText(ListTile, 'Server A'),
      );
      final second = tester.widget<ListTile>(
        find.widgetWithText(ListTile, 'Server B'),
      );
      expect(first.selected, isFalse);
      expect(second.selected, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('single-stream strip has no Sources button', (tester) async {
      await tester.pumpWidget(
        _app(
          const ReaderVideoStrip(
            chapterData: ChapterData(
              images: ['https://a/1.jpg'],
              videoUrls: ['https://cdn.example.com/hls/master.m3u8'],
            ),
          ),
        ),
      );
      expect(find.byKey(sourcePickerButtonKey), findsNothing);
      expect(find.byType(ChoiceChip), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows saving progress label when isSaving is true', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          const VideoPosterCard(
            streamCount: 1,
            onPlay: _noop,
            onSave: _noop,
            isSaving: true,
            saveProgress: 0.42,
          ),
        ),
      );

      expect(find.text('Saving 42%'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });

    testWidgets(
      'VideoPosterCard invokes onPlay after selecting a stream server',
      (tester) async {
        var selected = 0;
        int? playedIndex;
        await tester.pumpWidget(
          _app(
            StatefulBuilder(
              builder: (context, setState) => VideoPosterCard(
                title: 'Episode 1',
                streamCount: 2,
                streamUrls: const [
                  'https://cdn1.example/a.m3u8',
                  'https://cdn2.example/b.m3u8',
                ],
                streamLabels: const ['Server 1', 'Server 2'],
                selectedIndex: selected,
                onSelectStream: (idx) => setState(() => selected = idx),
                onPlay: () async => playedIndex = selected,
              ),
            ),
          ),
        );

        await tester.tap(find.text('Server 2'));
        await tester.pump();
        await tester.tap(find.text('Play video'));
        await tester.pump();

        expect(playedIndex, 1);
        expect(tester.takeException(), isNull);
      },
    );
  });
}

Future<void> _noop() async {}
