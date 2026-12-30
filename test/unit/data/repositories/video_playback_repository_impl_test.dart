import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_native/kuron_native_platform_interface.dart';
import 'package:nhasixapp/data/repositories/video_playback_repository_impl.dart';
import 'package:nhasixapp/domain/repositories/video_playback_repository.dart';

class _CapturedLaunch {
  _CapturedLaunch({
    required this.sources,
    required this.sourceId,
    required this.orientationMode,
    this.fallbackReferer,
    this.rescueFallbackPageUrl,
    this.webHeaders = const <String, String>{},
    this.webBaseHost,
  });

  final List<Map<String, dynamic>> sources;
  final String? sourceId;
  final String? orientationMode;
  final String? fallbackReferer;
  final String? rescueFallbackPageUrl;
  final Map<String, String> webHeaders;
  final String? webBaseHost;
}

class _FakeKuronPlatform extends KuronNativePlatform {
  final List<_CapturedLaunch> tracked = [];

  @override
  Stream<Map<String, dynamic>> get videoProgressEvents => const Stream.empty();

  @override
  Future<Map<String, dynamic>?> openTrackedVideoPlaylist({
    required String sessionId,
    required List<Map<String, dynamic>> sources,
    int initialPositionMs = 0,
    String? selectedSourceId,
    String? fallbackPageUrl,
    String? rescueFallbackPageUrl,
    String? title,
    String? sourcesLabel,
    String? openInBrowserLabel,
    String? copyLinkLabel,
    String? webSourceStripSelector,
    List<String> webSourceHostKeywords = const [],
    List<String> extraAdHosts = const [],
    List<String> webAllowedHosts = const [],
    String? fallbackReferer,
    Map<String, String> webHeaders = const {},
    String? webBaseHost,
    String? webBaseOrigin,
    bool webRequiresBypass = false,
    String? webBypassUserAgent,
    String? sourceId,
    String? orientationMode,
    Map<String, int>? themeColors,
  }) async {
    tracked.add(
      _CapturedLaunch(
        sources: sources,
        sourceId: sourceId,
        orientationMode: orientationMode,
        fallbackReferer: fallbackReferer,
        rescueFallbackPageUrl: rescueFallbackPageUrl,
        webHeaders: webHeaders,
        webBaseHost: webBaseHost,
      ),
    );
    return null;
  }
}

void main() {
  const view360 =
      'https://acheron.iwara.tv/view?filename=a_360.mp4&expires=1796831517';
  const viewSource =
      'https://acheron.iwara.tv/view?filename=a_Source.mp4&expires=1796831517';
  const directMp4 = 'https://cdn.example.com/clip.mp4';

  Map<String, dynamic> streamMap(String url, {String kind = 'progressive'}) {
    return {
      'id': url,
      'label': 'x',
      'url': url,
      'kind': kind,
      'headers': {'X-Site': 'www.iwara.tv'},
      'expiresAt': '2026-12-17T00:00:00.000Z',
    };
  }

  VideoPlaybackLaunchRequest request(
    String? template, {
    String? orientationMode,
    String? fallbackReferer,
    String? rescueFallbackPageUrl,
    Map<String, String> webHeaders = const <String, String>{},
    String? webBaseHost,
    String? webBaseOrigin,
    bool webRequiresBypass = false,
    String? webBypassUserAgent,
  }) {
    return VideoPlaybackLaunchRequest(
      sessionId: 's1',
      sourceId: 'iwara',
      iwaraRelayTemplate: template,
      orientationMode: orientationMode,
      fallbackReferer: fallbackReferer,
      rescueFallbackPageUrl: rescueFallbackPageUrl,
      webHeaders: webHeaders,
      webBaseHost: webBaseHost,
      webBaseOrigin: webBaseOrigin,
      webRequiresBypass: webRequiresBypass,
      webBypassUserAgent: webBypassUserAgent,
      sources: [
        streamMap(view360),
        streamMap(viewSource),
        streamMap(directMp4),
      ],
    );
  }

  test(
    'wraps every iwara view url, preserves kind/headers/expiresAt',
    () async {
      final fake = _FakeKuronPlatform();
      KuronNativePlatform.instance = fake;
      final repo = VideoPlaybackRepositoryImpl();

      await repo.openTrackedPlaylist(
        request(
          'https://ss.ixq.pp.ua/view?url={url}',
          rescueFallbackPageUrl: 'https://chapter.example/ep1',
        ),
      );

      expect(fake.tracked, hasLength(1));
      final launched = fake.tracked.single;
      expect(launched.sourceId, 'iwara');
      expect(launched.rescueFallbackPageUrl, 'https://chapter.example/ep1');
      expect(launched.sources, hasLength(3));
      for (final s in launched.sources.take(2)) {
        expect(
          (s['url'] as String).startsWith('https://ss.ixq.pp.ua/view?url='),
          isTrue,
        );
        // Everything but the URL passes through untouched.
        expect(s['kind'], 'progressive');
        expect(s['headers'], {'X-Site': 'www.iwara.tv'});
        expect(s['expiresAt'], '2026-12-17T00:00:00.000Z');
      }
      // Non-Iwara map is returned as-is (same instance, same URL).
      expect(launched.sources[2]['url'], directMp4);
    },
  );

  test(
    'bare base template normalizes; disabled relay leaves urls direct',
    () async {
      final fake = _FakeKuronPlatform();
      KuronNativePlatform.instance = fake;
      final repo = VideoPlaybackRepositoryImpl();

      await repo.openTrackedPlaylist(request('https://ss.ixq.pp.ua'));
      expect(
        (fake.tracked.single.sources[0]['url'] as String).startsWith(
          'https://ss.ixq.pp.ua/view?url=',
        ),
        isTrue,
      );

      fake.tracked.clear();
      await repo.openTrackedPlaylist(request(null));
      expect(fake.tracked.single.sources[0]['url'], view360);
      expect(fake.tracked.single.sources[1]['url'], viewSource);
    },
  );

  test(
    'forwards orientationMode to the native player, null by default',
    () async {
      final fake = _FakeKuronPlatform();
      KuronNativePlatform.instance = fake;
      final repo = VideoPlaybackRepositoryImpl();

      await repo.openTrackedPlaylist(request(null, orientationMode: 'auto'));
      expect(fake.tracked.single.orientationMode, 'auto');

      fake.tracked.clear();
      await repo.openTrackedPlaylist(request(null));
      expect(fake.tracked.single.orientationMode, isNull);
    },
  );

  test(
    'forwards chapter fallbackReferer and webHeaders to the player',
    () async {
      final fake = _FakeKuronPlatform();
      KuronNativePlatform.instance = fake;
      final repo = VideoPlaybackRepositoryImpl();

      await repo.openTrackedPlaylist(
        request(
          null,
          fallbackReferer: 'https://chapter.example/watch/1',
          webHeaders: const {'User-Agent': 'DesktopUA/1.0'},
          webBaseHost: 'chapter.example',
        ),
      );

      expect(
        fake.tracked.single.fallbackReferer,
        'https://chapter.example/watch/1',
      );
      expect(fake.tracked.single.webHeaders, {'User-Agent': 'DesktopUA/1.0'});
      expect(fake.tracked.single.webBaseHost, 'chapter.example');
    },
  );
}
