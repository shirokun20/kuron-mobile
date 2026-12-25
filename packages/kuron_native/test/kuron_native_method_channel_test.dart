import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_native/kuron_native.dart';
import 'package:kuron_native/kuron_native_method_channel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  MethodChannelKuronNative platform = MethodChannelKuronNative();
  const MethodChannel channel = MethodChannel('kuron_native');

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
          return '42';
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('getPlatformVersion', () async {
    expect(await platform.getPlatformVersion(), '42');
  });

  test('starts and cancels HLS through the native facade', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return call.method == 'startHlsDownload' ? 'hls_42' : true;
        });
    final native = KuronNative();
    final id = await native.startHlsDownload(
      url: 'https://cdn.example.com/720.m3u8',
      fileName: 'episode.mp4',
      audioUrl: 'https://cdn.example.com/audio.m3u8',
      headers: {'User-Agent': 'test'},
      referer: 'https://example.com',
      estimatedBytes: 1000,
      outputDir: '/storage/custom',
      unmeteredOnly: true,
      notifyOnTerminal: false,
    );
    expect(id, 'hls_42');
    expect(await native.cancelHlsDownload(id!), isTrue);
    expect(calls.first.method, 'startHlsDownload');
    expect(calls.first.arguments, containsPair('estimatedBytes', 1000));
    expect(calls.first.arguments, containsPair('outputDir', '/storage/custom'));
    expect(calls.first.arguments, containsPair('unmeteredOnly', true));
    expect(calls.first.arguments, containsPair('notifyOnTerminal', false));
    expect(
      calls.first.arguments,
      containsPair('headers', {'User-Agent': 'test'}),
    );
    expect(calls.last.method, 'cancelHlsDownload');
    expect(calls.last.arguments, {'downloadId': id});
  });

  group('PDF Conversion Progress Callback Lifecycle', () {
    test('resets onPdfProgress callback to null on success', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
            if (methodCall.method == 'convertImagesToPdf') {
              // Send progress
              await platform.handleMethodCallForTest(
                const MethodCall('onProgress', {
                  'progress': 50,
                  'message': 'Halfway',
                }),
              );
              return {'success': true, 'pdfPath': '/out.pdf'};
            }
            return null;
          });

      int progressCount = 0;
      await platform.convertImagesToPdf(
        imagePaths: ['/a.jpg'],
        outputPath: '/out.pdf',
        onProgress: (p, m) => progressCount++,
      );

      expect(progressCount, 1);

      // Trigger another onProgress call after conversion has finished.
      // Since callback is reset to null in finally, progressCount must NOT increase!
      await platform.handleMethodCallForTest(
        const MethodCall('onProgress', {'progress': 100, 'message': 'Done'}),
      );
      expect(progressCount, 1);
    });

    test('resets onPdfProgress callback to null on error', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
            if (methodCall.method == 'convertImagesToPdf') {
              throw PlatformException(
                code: 'PDF_CONVERSION_FAILED',
                message: 'OOM',
              );
            }
            return null;
          });

      int progressCount = 0;
      await expectLater(
        platform.convertImagesToPdf(
          imagePaths: ['/a.jpg'],
          outputPath: '/out.pdf',
          onProgress: (p, m) => progressCount++,
        ),
        throwsA(isA<PlatformException>()),
      );

      // Trigger onProgress after failure
      await platform.handleMethodCallForTest(
        const MethodCall('onProgress', {'progress': 100, 'message': 'Stale'}),
      );
      expect(progressCount, 0);
    });
  });

  group('Native Bitmap Image Ops', () {
    test('compressImageFile forwards arguments and returns boolean', () async {
      MethodCall? capturedCall;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
            capturedCall = methodCall;
            return true;
          });

      final result = await platform.compressImageFile(
        inputPath: '/in.png',
        outputPath: '/out.jpg',
        maxDimension: 1200,
        quality: 80,
      );

      expect(result, isTrue);
      expect(capturedCall?.method, 'compressImageFile');
      expect(capturedCall?.arguments, {
        'inputPath': '/in.png',
        'outputPath': '/out.jpg',
        'maxDimension': 1200,
        'quality': 80,
      });
    });

    test(
      'buildBubbleMosaicFile forwards arguments and returns boolean',
      () async {
        MethodCall? capturedCall;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
              capturedCall = methodCall;
              return true;
            });

        final boxes = [
          {'x': 10, 'y': 20, 'w': 100, 'h': 50},
        ];
        final result = await platform.buildBubbleMosaicFile(
          inputPath: '/page.jpg',
          outputPath: '/mosaic.jpg',
          boxes: boxes,
          quality: 82,
          capBytes: 512000,
        );

        expect(result, isTrue);
        expect(capturedCall?.method, 'buildBubbleMosaicFile');
        expect(capturedCall?.arguments, {
          'inputPath': '/page.jpg',
          'outputPath': '/mosaic.jpg',
          'boxes': boxes,
          'quality': 82,
          'capBytes': 512000,
        });
      },
    );

    test(
      'decodeStaticPreviewFile forwards arguments and defaults null to false',
      () async {
        MethodCall? capturedCall;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
              capturedCall = methodCall;
              return null;
            });

        final result = await platform.decodeStaticPreviewFile(
          inputPath: '/anim.webp',
          outputPath: '/preview.jpg',
          quality: 75,
        );

        expect(result, isFalse);
        expect(capturedCall?.method, 'decodeStaticPreviewFile');
        expect(capturedCall?.arguments, {
          'inputPath': '/anim.webp',
          'outputPath': '/preview.jpg',
          'quality': 75,
        });
      },
    );
  });

  group('sniffVideoStreams', () {
    test('forwards arguments and normalizes returned stream maps', () async {
      MethodCall? capturedCall;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
            capturedCall = methodCall;
            return <Object?>[
              <Object?, Object?>{
                'url': 'https://cdn.example.com/video/master.m3u8',
                'referer': 'https://embed.example.com/',
                'userAgent': 'CustomUA/1.0',
                'mimeHint': 'application/vnd.apple.mpegurl',
              },
            ];
          });

      final streams = await platform.sniffVideoStreams(
        url: 'https://embed.example.com/watch/1',
        headers: {'Referer': 'https://example.com/'},
        timeoutMs: 12000,
        allowedHosts: ['cdn.example.com'],
      );

      expect(capturedCall?.method, 'sniffVideoStreams');
      expect(capturedCall?.arguments, {
        'url': 'https://embed.example.com/watch/1',
        'headers': {'Referer': 'https://example.com/'},
        'timeoutMs': 12000,
        'allowedHosts': ['cdn.example.com'],
      });
      expect(streams, [
        {
          'url': 'https://cdn.example.com/video/master.m3u8',
          'referer': 'https://embed.example.com/',
          'userAgent': 'CustomUA/1.0',
          'mimeHint': 'application/vnd.apple.mpegurl',
        },
      ]);
    });

    test('forwards sniffTriggerSelectors only when non-empty', () async {
      MethodCall? capturedCall;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
            capturedCall = methodCall;
            return <Object?>[];
          });

      await platform.sniffVideoStreams(
        url: 'https://embed.example.com/watch/1',
        sniffTriggerSelectors: ['#vserver.play-button'],
      );
      expect(capturedCall?.arguments['sniffTriggerSelectors'], [
        '#vserver.play-button',
      ]);

      await platform.sniffVideoStreams(
        url: 'https://embed.example.com/watch/2',
      );
      expect(capturedCall?.arguments, isNot(contains('sniffTriggerSelectors')));
    });

    test('returns empty list when native channel returns null', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
            return null;
          });

      final streams = await platform.sniffVideoStreams(
        url: 'https://embed.example.com/watch/2',
      );

      expect(streams, isEmpty);
    });
  });

  group('startDownload & getDownloadStatus', () {
    test('startDownload forwards referer and destinationDir', () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
            calls.add(methodCall);
            return '99';
          });

      final id = await platform.startDownload(
        url: 'https://cdn.example.com/v.mp4',
        fileName: 'clip.mp4',
        destinationDir: 'Kuron',
        referer: 'https://oppai.stream/',
      );

      expect(id, '99');
      expect(calls.single.method, 'startDownload');
      expect(calls.single.arguments, {
        'url': 'https://cdn.example.com/v.mp4',
        'fileName': 'clip.mp4',
        'destinationDir': 'Kuron',
        'savePath': null,
        'outputDir': null,
        'title': null,
        'description': null,
        'mimeType': null,
        'cookie': null,
        'userAgent': null,
        'referer': 'https://oppai.stream/',
        'sourceId': null,
        'contentId': null,
      });
    });

    test(
      'startDownload forwards sourceId and contentId for foldering',
      () async {
        final calls = <MethodCall>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
              calls.add(methodCall);
              return '100';
            });

        final id = await platform.startDownload(
          url: 'https://cdn.example.com/v.mp4',
          fileName: 'clip.mp4',
          sourceId: 'javtiful',
          contentId: '116975',
        );

        expect(id, '100');
        final args = calls.single.arguments as Map;
        expect(args['sourceId'], 'javtiful');
        expect(args['contentId'], '116975');
      },
    );

    test('getDownloadStatus returns native status map', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
            expect(methodCall.method, 'getDownloadStatus');
            expect(methodCall.arguments, {'downloadId': '99'});
            return {
              'status': 'running',
              'bytesDownloaded': 512,
              'totalBytes': 1024,
              'reason': 0,
              'localUri': null,
            };
          });

      final status = await platform.getDownloadStatus('99');
      expect(status?['status'], 'running');
      expect(status?['bytesDownloaded'], 512);
      expect(status?['totalBytes'], 1024);
    });
  });

  group('openVideoPlaylist', () {
    test('forwards structured sources, selectedSourceId, and labels', () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
            calls.add(methodCall);
            return null;
          });

      await platform.openVideoPlaylist(
        sources: const [
          {
            'id': 'p6-720',
            'label': 'Server 6 - Audinifer',
            'url': 'https://audinifer.com/master.m3u8',
            'kind': 'hls',
            'referer': 'https://audinifer.com/',
          },
        ],
        selectedSourceId: 'p6-720',
        fallbackPageUrl: 'https://lk21layarkaca21.cam/eps/sample/',
        title: 'Episode 1',
        sourcesLabel: 'Sources',
        openInBrowserLabel: 'Open in browser',
        copyLinkLabel: 'Copy link',
      );

      expect(calls.single.method, 'openVideoPlaylist');
      expect(calls.single.arguments, {
        'sources': [
          {
            'id': 'p6-720',
            'label': 'Server 6 - Audinifer',
            'url': 'https://audinifer.com/master.m3u8',
            'kind': 'hls',
            'referer': 'https://audinifer.com/',
          },
        ],
        'selectedSourceId': 'p6-720',
        'fallbackPageUrl': 'https://lk21layarkaca21.cam/eps/sample/',
        'title': 'Episode 1',
        'sourcesLabel': 'Sources',
        'openInBrowserLabel': 'Open in browser',
        'copyLinkLabel': 'Copy link',
      });
    });

    test('forwards webAllowedHosts when non-empty', () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
            calls.add(methodCall);
            return null;
          });

      await platform.openVideoPlaylist(
        sources: const [
          {
            'id': 's2',
            'label': 'Server 2',
            'url': 'https://morencius.com/embed/omega',
            'kind': 'page',
          },
        ],
        webAllowedHosts: const ['abyss.to', 'iamcdn.net'],
      );

      expect(calls.single.method, 'openVideoPlaylist');
      expect(calls.single.arguments['webAllowedHosts'], [
        'abyss.to',
        'iamcdn.net',
      ]);
    });

    test('Item #242 tracked playlist forwards webRequiresBypass/webBypassUserAgent', () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
            calls.add(methodCall);
            return {'sessionId': 's1'};
          });

      await platform.openTrackedVideoPlaylist(
        sessionId: 's1',
        sources: const [
          {'id': 's1', 'url': 'https://cdn.example.com/clip.m3u8'},
        ],
        webRequiresBypass: true,
        webBypassUserAgent: 'BypassUA/1.0',
      );
      expect(calls.single.method, 'openTrackedVideoPlaylist');
      expect(calls.single.arguments['webRequiresBypass'], isTrue);
      expect(calls.single.arguments['webBypassUserAgent'], 'BypassUA/1.0');

      // Bypass policy with NO stored UA: flag still forwarded (native
      // then keeps the stock WebView UA), UA key omitted.
      calls.clear();
      await platform.openTrackedVideoPlaylist(
        sessionId: 's1',
        sources: const [
          {'id': 's1', 'url': 'https://cdn.example.com/clip.m3u8'},
        ],
        webRequiresBypass: true,
      );
      expect(calls.single.arguments['webRequiresBypass'], isTrue);
      expect(
        (calls.single.arguments as Map).containsKey('webBypassUserAgent'),
        isFalse,
      );

      // Non-bypass defaults: both keys omitted (existing behavior).
      calls.clear();
      await platform.openTrackedVideoPlaylist(
        sessionId: 's1',
        sources: const [
          {'id': 's1', 'url': 'https://cdn.example.com/clip.m3u8'},
        ],
      );
      expect(
        (calls.single.arguments as Map).containsKey('webRequiresBypass'),
        isFalse,
      );
    });

    test('forwards orientationMode when set, omits it when null', () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
            calls.add(methodCall);
            return null;
          });

      await platform.openVideoPlaylist(
        sources: const [
          {'id': 's1', 'url': 'https://cdn.example.com/clip.mp4'},
        ],
        orientationMode: 'landscape',
      );
      expect(calls.single.method, 'openVideoPlaylist');
      expect(calls.single.arguments['orientationMode'], 'landscape');

      calls.clear();
      await platform.openVideoPlayer(
        url: 'https://cdn.example.com/clip.mp4',
        orientationMode: ' portrait ',
      );
      expect(calls.single.method, 'openVideoPlayer');
      expect(calls.single.arguments['orientationMode'], 'portrait');

      calls.clear();
      await platform.openVideoPlaylist(
        sources: const [
          {'id': 's1', 'url': 'https://cdn.example.com/clip.mp4'},
        ],
      );
      expect(
        (calls.single.arguments as Map).containsKey('orientationMode'),
        isFalse,
      );
    });

    test('sniffVideoStreams forwards extraAdHosts when provided', () async {
      MethodCall? capturedCall;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
            capturedCall = methodCall;
            return const <dynamic>[];
          });

      await platform.sniffVideoStreams(
        url: 'https://example.com/watch/1',
        allowedHosts: const ['cdn.example.com'],
        extraAdHosts: const ['ads.example.com'],
      );

      expect(capturedCall?.method, 'sniffVideoStreams');
      expect(capturedCall?.arguments['extraAdHosts'], ['ads.example.com']);
    });

    test(
      'sniffVideoStreams omits extraAdHosts when empty (backward compat)',
      () async {
        MethodCall? capturedCall;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
              capturedCall = methodCall;
              return const <dynamic>[];
            });

        await platform.sniffVideoStreams(url: 'https://example.com/watch/1');

        expect(capturedCall?.arguments, isNot(contains('extraAdHosts')));
      },
    );

    test('sniffVideoStreams forwards profile and requestId, cancelSniffVideoStreams cancels', () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
            calls.add(methodCall);
            if (methodCall.method == 'sniffVideoStreams') return const [];
            return true;
          });

      await platform.sniffVideoStreams(
        url: 'https://hanime.tv/videos/hentai/sample',
        profile: 'hanime',
        requestId: 'req-hanime-1',
      );
      await platform.cancelSniffVideoStreams(requestId: 'req-hanime-1');

      expect(calls[0].method, 'sniffVideoStreams');
      expect(calls[0].arguments['profile'], 'hanime');
      expect(calls[0].arguments['requestId'], 'req-hanime-1');
      expect(calls[1].method, 'cancelSniffVideoStreams');
      expect(calls[1].arguments, {'requestId': 'req-hanime-1'});
    });
  });
}
