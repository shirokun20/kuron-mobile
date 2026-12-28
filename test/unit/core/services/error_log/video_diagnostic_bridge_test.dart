import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nhasixapp/core/services/error_log/video_diagnostic_bridge.dart';

void main() {
  group('VideoDiagnosticSanitizer strict parsing', () {
    test('hostOf is HTTP(S)-only host-only, userinfo/query stripped', () {
      expect(
        VideoDiagnosticSanitizer.sanitizeHost(
          'https://user:p%40ss@cdn.example.com:8443/embed/x?token=abc#frag',
        ),
        'cdn.example.com',
      );
      expect(
        VideoDiagnosticSanitizer.sanitizeHost('http://EXAMPLE.com/a'),
        'example.com',
      );
      expect(VideoDiagnosticSanitizer.sanitizeHost('ftp://example.com/'), '');
      expect(VideoDiagnosticSanitizer.sanitizeHost('javascript:alert(1)'), '');
      expect(VideoDiagnosticSanitizer.sanitizeHost('example.com/path'), '');
      expect(VideoDiagnosticSanitizer.sanitizeHost(null), '');
    });

    test('query is never recovered as a host', () {
      expect(VideoDiagnosticSanitizer.sanitizeHost('?token=secret'), '');
      expect(
        VideoDiagnosticSanitizer.sanitizeConfigHost('example.com?token=secret'),
        '',
      );
      expect(VideoDiagnosticSanitizer.sanitizeConfigHost('?token=secret'), '');
      expect(
        VideoDiagnosticSanitizer.sanitizeConfigHost('example.com/path?x=1'),
        '',
      );
    });

    test('encoded (%0d/%0a) and control chars rejected, never decoded', () {
      expect(
        VideoDiagnosticSanitizer.sanitizeConfigHost('example.com%0a.evil.test'),
        '',
      );
      expect(
        VideoDiagnosticSanitizer.sanitizeHost(
          'https://example.com%0a.evil.test/x',
        ),
        '',
      );
      expect(
        VideoDiagnosticSanitizer.sanitizeHost('https://exa%0dmple.com/x'),
        '',
      );
      expect(
        VideoDiagnosticSanitizer.sanitizeHost('https://example.com/\r\nX: y'),
        '',
      );
      expect(
        VideoDiagnosticSanitizer.sanitizeConfigHost('exa\r\nmple.com'),
        '',
      );
      expect(VideoDiagnosticSanitizer.sanitizeConfigHost('exam ple.com'), '');
    });

    test('config host accepts bare hostnames and HTTP(S) URLs only', () {
      expect(VideoDiagnosticSanitizer.sanitizeConfigHost('voe.sx'), 'voe.sx');
      expect(
        VideoDiagnosticSanitizer.sanitizeConfigHost(
          'https://Edge.CDN.test/p?q=1',
        ),
        'edge.cdn.test',
      );
      expect(VideoDiagnosticSanitizer.sanitizeConfigHost('ftp://voe.sx/'), '');
      expect(VideoDiagnosticSanitizer.sanitizeConfigHost('user@voe.sx'), '');
    });

    test('origin is strict scheme://host[:port]', () {
      expect(
        VideoDiagnosticSanitizer.sanitizeOrigin(
          'https://user@example.com:8443/p?q=1',
        ),
        'https://example.com:8443',
      );
      expect(VideoDiagnosticSanitizer.sanitizeOrigin('ftp://x.test/'), '');
      expect(
        VideoDiagnosticSanitizer.sanitizeOrigin(
          'https://example.com%0a.evil.test/',
        ),
        '',
      );
    });

    test('token and scheme label allowlists', () {
      expect(VideoDiagnosticSanitizer.sanitizeToken('Src-1'), 'src-1');
      expect(
        VideoDiagnosticSanitizer.sanitizeToken('<script>alert(1)</script>'),
        '',
      );
      expect(VideoDiagnosticSanitizer.sanitizeToken('tok?en=1'), '');
      expect(VideoDiagnosticSanitizer.sanitizeSchemeLabel('Intent'), 'intent');
      expect(VideoDiagnosticSanitizer.sanitizeSchemeLabel('<script>'), 'other');
      expect(VideoDiagnosticSanitizer.sanitizeSchemeLabel(null), 'other');
      expect(VideoDiagnosticSanitizer.sanitizeSchemeLabel('ftp'), 'other');
      expect(VideoDiagnosticSanitizer.sanitizeSchemeLabel('HTTPS'), 'https');
      expect(VideoDiagnosticSanitizer.sanitizeKind('HLS'), 'hls');
      expect(VideoDiagnosticSanitizer.sanitizeKind('webm'), 'other');
      expect(VideoDiagnosticSanitizer.sanitizeKind('<script>'), 'other');
      expect(VideoDiagnosticSanitizer.sanitizeKind(null), 'other');
    });

    test('headerKeys drops sensitive keys and sorts', () {
      expect(
        VideoDiagnosticSanitizer.headerKeys([
          'Referer',
          'Cookie',
          'Authorization',
          'X-Custom',
          'proxy-authorization',
        ]),
        ['referer', 'x-custom'],
      );
    });
  });

  group('VideoDiagnosticRateLimiter', () {
    test('dedupes repeats and caps total admissions', () {
      final limiter = VideoDiagnosticRateLimiter(maxEventsPerSession: 3);
      expect(limiter.admit('blocked-nav', 'a.com'), isTrue);
      expect(limiter.admit('blocked-nav', 'a.com'), isFalse);
      expect(limiter.admit('blocked-nav', 'b.com'), isTrue);
      expect(limiter.admit('ssl-error', 'c.com'), isTrue);
      expect(limiter.admit('page-finished', 'd.com'), isFalse);
      expect(limiter.admittedCount, 3);
    });
  });

  group('VideoDiagnosticBridge', () {
    late List<Map<String, dynamic>> recorded;
    late List<bool> nativeFlags;
    late bool enabled;
    late VideoDiagnosticBridge bridge;

    setUp(() {
      recorded = [];
      nativeFlags = [];
      enabled = true;
      bridge = VideoDiagnosticBridge(
        recorder:
            ({
              required String sourceId,
              required String feature,
              int? statusCode,
              required String message,
              String? urlPath,
              bool bypassExclusion = false,
            }) async {
              recorded.add({
                'sourceId': sourceId,
                'feature': feature,
                'statusCode': statusCode,
                'message': message,
                'urlPath': urlPath,
                'bypassExclusion': bypassExclusion,
              });
            },
        isEnabled: () async => enabled,
        setNativeEnabled: (flag) async => nativeFlags.add(flag),
      );
    });

    tearDown(() async => bridge.detach());

    test(
      'blocked-nav records typed fields only; malicious extras never leak',
      () async {
        await bridge.handleEvent({
          'event': 'blocked-nav',
          // Attacker-controlled extras a strict payload must ignore:
          'url': 'https://ads.example.com/pop?token=SECRET',
          'host': 'ads.example.com',
          'reason': 'outside-web-allowed-hosts',
          'isForMainFrame': true,
          'isRedirect': false,
          'errorDescription':
              '<script>fetch("https://evil.test/?c=SECRET")</script>',
          'titleTag': 'SECRET <b>title</b>',
          'label': 'SECRET',
        });
        expect(recorded, hasLength(1));
        final message = recorded.single['message'].toString();
        expect(message, contains('outside-web-allowed-hosts'));
        expect(message, contains('host=ads.example.com'));
        expect(recorded.single['statusCode'], 403);
        expect(recorded.single['bypassExclusion'], isTrue);
        expect(recorded.single['urlPath'], 'ads.example.com');
        expect(message, isNot(contains('SECRET')));
        expect(message, isNot(contains('<')));
        expect(message, isNot(contains('/pop')));
        expect(message, isNot(contains('token')));
      },
    );

    test(
      'received-error emits errorCode only, never the description',
      () async {
        await bridge.handleEvent({
          'event': 'received-error',
          'errorCode': -2,
          'errorDescription': 'net::ERR failed https://x.test/?token=SECRET',
          'host': 'cdn.example.com',
        });
        final message = recorded.single['message'].toString();
        expect(message, contains('errorCode=-2'));
        expect(message, isNot(contains('SECRET')));
        expect(message, isNot(contains('net::')));
      },
    );

    test('non-http blocked-nav emits scheme label only', () async {
      await bridge.handleEvent({
        'event': 'blocked-nav',
        'scheme': 'intent',
        'host': 'intent://SECRET-token@evil.test/#Intent;end',
        'reason': 'non-http-scheme',
        'isForMainFrame': false,
      });
      final message = recorded.single['message'].toString();
      expect(message, contains('reason=non-http-scheme'));
      expect(message, contains('scheme=intent'));
      expect(message, isNot(contains('SECRET')));
      expect(message, isNot(contains('evil.test')));
    });

    test('launch never leaks header values or sensitive keys', () async {
      await bridge.handleEvent({
        'event': 'launch',
        'sourceId': 'SomeSource',
        'titleTag': 'A Title?token=SECRET',
        'host': 'embed.example.com',
        'url': 'https://embed.example.com/e?auth=SECRET',
        'webBaseHost': 'example.com?x=SECRET',
        'webBaseOrigin': 'https://example.com/base?token=SECRET',
        'webAllowedHosts': [
          'embed.example.com',
          'cdn.example.com?y=SECRET',
          'ok.test%0a.evil',
        ],
        'fallbackRefererHost': 'https://ref.example.com/r?z=SECRET',
        'headerKeys': ['Referer', 'Cookie', 'Authorization'],
        'sensitiveHeaderKeyCount': 2,
        'hasCookies': true,
      });
      final message = recorded.single['message'].toString();
      expect(message, contains('headerKeys=referer'));
      expect(message, contains('hasCookies=true'));
      expect(message, contains('sensitiveHeaderKeys=2'));
      // Query-tainted / encoded hosts rejected, clean values survive.
      expect(message, contains('webAllowedHosts=embed.example.com'));
      expect(message, isNot(contains('SECRET')));
      expect(message.toLowerCase(), isNot(contains('cookie=')));
      expect(recorded.single['sourceId'], 'somesource');
    });

    test(
      'console-message records structured classifiers only, no free text',
      () async {
        await bridge.handleEvent({
          'event': 'console-message',
          'level': 'error',
          'sourceId': 'anihentai',
          'sourceHost': 'www.nhplayer.com',
          'host': 'anihentai.com?token=SECRET',
          'line': 42,
          'httpStatus': 403,
          'errorClass': 'TypeError',
          'netError': 'ERR_NAME_NOT_RESOLVED',
          // Attacker-controlled extras a structured payload must
          // never persist (Codex rounds 1-3):
          'message': 'Request rejected Basic ZGVtbzpsZXRtZWlu cookie=cf_clearance=TOPSECRET',
          'url': 'https://www.nhplayer.com/v/x?token=SECRET',
        });
        expect(recorded, hasLength(1));
        final message = recorded.single['message'].toString();
        expect(message, contains('level=error'));
        expect(message, contains('sourceHost=www.nhplayer.com'));
        expect(message, contains('line=42'));
        expect(message, contains('httpStatus=403'));
        expect(message, contains('errorClass=typeerror'));
        expect(message, contains('netError=err_name_not_resolved'));
        expect(message, isNot(contains('SECRET')));
        expect(message, isNot(contains('ZGVtbzpsZXRtZWlu')));
        expect(message, isNot(contains('message=')));
        expect(recorded.single['sourceId'], 'anihentai');
        expect(recorded.single['feature'], 'video.webpage.console-message');
        // Structured dedupe: identical classifiers collapse.
        await bridge.handleEvent({
          'event': 'console-message',
          'level': 'error',
          'sourceId': 'anihentai',
          'sourceHost': 'www.nhplayer.com',
          'line': 7,
          'httpStatus': 403,
          'errorClass': 'TypeError',
          'netError': 'ERR_NAME_NOT_RESOLVED',
        });
        expect(recorded, hasLength(1));
      },
    );

    test('console-message drops synthetic ERR_ tokens (round 4)', () async {
      await bridge.handleEvent({
        'event': 'console-message',
        'level': 'error',
        'sourceHost': 'www.nhplayer.com',
        'line': 1,
        'netError': 'ERR_ZGVTDZPSZXRZZWLU',
        'errorClass': 'err_zgvtdzpszxrzzwlu',
      });
      expect(recorded, hasLength(1));
      final message = recorded.single['message'].toString();
      expect(message, isNot(contains('ZGVTDZP')));
      expect(message, isNot(contains('zgvtdzp')));
      expect(message, isNot(contains('netError')));
      expect(message, isNot(contains('errorClass')));
    });

    test('console-message drops malformed classifier values', () async {
      await bridge.handleEvent({
        'event': 'console-message',
        'level': 'bogus-level',
        'sourceHost': 'www.nhplayer.com',
        'line': -5,
        'httpStatus': 9999,
        'errorClass': 'x=SECRET<bad>',
        'netError': 'bad/token?x=1',
      });
      expect(recorded, hasLength(1));
      final message = recorded.single['message'].toString();
      expect(message, contains('level=other'));
      expect(message, isNot(contains('SECRET')));
      expect(message, isNot(contains('httpStatus')));
      expect(message, isNot(contains('errorClass')));
      expect(message, isNot(contains('netError')));
    });

    test('subframe-http-error records status and mainFrame=false', () async {
      await bridge.handleEvent({
        'event': 'subframe-http-error',
        'statusCode': 403,
        'host': 'www.nhplayer.com',
      });
      expect(recorded, hasLength(1));
      final message = recorded.single['message'].toString();
      expect(message, contains('status=403'));
      expect(message, contains('host=www.nhplayer.com'));
      expect(message, contains('mainFrame=false'));
      expect(recorded.single['statusCode'], 403);
      expect(recorded.single['feature'], 'video.webpage.subframe-http-error');
    });

    test('subframe-http-error records sanitized path basename only', () async {
      await bridge.handleEvent({
        'event': 'subframe-http-error',
        'statusCode': 403,
        'host': 'nhplayer.com',
        'pathBasename': 'Player-Core-V2.PHP',
      });
      expect(recorded, hasLength(1));
      final message = recorded.single['message'].toString();
      expect(message, contains('path=player-core-v2.php'));
    });

    test(
      'subframe-http-error drops dirty pathBasename, keeps no token',
      () async {
        await bridge.handleEvent({
          'event': 'subframe-http-error',
          'statusCode': 403,
          'host': 'nhplayer.com',
          'pathBasename': '../../player.php?token=SECRET',
        });
        expect(recorded, hasLength(1));
        final message = recorded.single['message'].toString();
        expect(message, isNot(contains('path=')));
        expect(message, isNot(contains('SECRET')));
        expect(message, isNot(contains('..')));
      },
    );

    test('subframe-http-error dedupe distinguishes endpoints', () async {
      await bridge.handleEvent({
        'event': 'subframe-http-error',
        'statusCode': 403,
        'host': 'nhplayer.com',
        'pathBasename': 'player.php',
      });
      await bridge.handleEvent({
        'event': 'subframe-http-error',
        'statusCode': 403,
        'host': 'nhplayer.com',
        'pathBasename': 'track-play.php',
      });
      await bridge.handleEvent({
        'event': 'subframe-http-error',
        'statusCode': 403,
        'host': 'nhplayer.com',
        'pathBasename': 'player.php',
      });
      expect(recorded, hasLength(2));
    });

    test('sanitizePathBasename is charset-strict and lowercase', () {
      expect(
        VideoDiagnosticSanitizer.sanitizePathBasename('track-play.php'),
        'track-play.php',
      );
      expect(
        VideoDiagnosticSanitizer.sanitizePathBasename('PLAYER.PHP'),
        'player.php',
      );
      expect(VideoDiagnosticSanitizer.sanitizePathBasename(''), '');
      expect(VideoDiagnosticSanitizer.sanitizePathBasename(null), '');
      expect(VideoDiagnosticSanitizer.sanitizePathBasename('a%2fb.php'), '');
      expect(VideoDiagnosticSanitizer.sanitizePathBasename('a/b.php'), '');
      expect(VideoDiagnosticSanitizer.sanitizePathBasename('-player.php'), '');
      // Endpoint allowlist: shape-valid but unknown names drop.
      expect(VideoDiagnosticSanitizer.sanitizePathBasename('unknown.php'), '');
      expect(VideoDiagnosticSanitizer.sanitizePathBasename('player.php5'), '');
    });

    test('subframe-http-error basename gated to nhplayer hosts', () async {
      await bridge.handleEvent({
        'event': 'subframe-http-error',
        'statusCode': 403,
        'host': 'example.com',
        'pathBasename': 'player.php',
      });
      expect(recorded, hasLength(1));
      final message = recorded.single['message'].toString();
      expect(message, isNot(contains('path=')));
      expect(message, contains('host=example.com'));
    });

    test('duplicate events are suppressed within a session', () async {
      final event = {'event': 'page-finished', 'host': 'cdn.example.com'};
      await bridge.handleEvent(event);
      await bridge.handleEvent(event);
      expect(recorded, hasLength(1));
    });

    test('opt-out: attach does not subscribe and native stays off', () async {
      enabled = false;
      final controller = StreamController<Map<String, dynamic>>.broadcast();
      addTearDown(controller.close);
      expect(await bridge.attach(controller.stream), isFalse);
      expect(bridge.isAttached, isFalse);
      expect(nativeFlags, [false]);
      controller.add({'event': 'page-started', 'host': 'cdn.example.com'});
      await Future<void>.delayed(Duration.zero);
      expect(recorded, isEmpty);
      // Events are dropped at the gate even via the test seam.
      await bridge.handleEvent({
        'event': 'page-started',
        'host': 'cdn.example.com',
      });
      expect(recorded, isEmpty);
    });

    test(
      'attach/detach lifecycle with enable toggle via refreshEnabled',
      () async {
        final controller = StreamController<Map<String, dynamic>>();
        addTearDown(controller.close);
        expect(await bridge.attach(controller.stream), isTrue);
        expect(bridge.isAttached, isTrue);
        expect(nativeFlags, [true]);
        // Idempotent second attach.
        expect(await bridge.attach(controller.stream), isFalse);

        controller.add({'event': 'page-started', 'host': 'cdn.example.com'});
        await Future<void>.delayed(Duration.zero);
        expect(recorded, hasLength(1));

        // Opt out: refresh detaches subscription + native flag off.
        enabled = false;
        await bridge.refreshEnabled();
        expect(bridge.isAttached, isFalse);
        expect(nativeFlags.last, isFalse);
        controller.add({'event': 'page-started', 'host': 'other.test'});
        await Future<void>.delayed(Duration.zero);
        expect(recorded, hasLength(1));

        // Opt back in: refresh re-subscribes (new listen on same stream
        // is impossible after cancel for single-subscription controllers,
        // so use the stored broadcast semantics via a fresh attach).
        await bridge.detach();
        enabled = true;
        final controller2 = StreamController<Map<String, dynamic>>.broadcast();
        addTearDown(controller2.close);
        expect(await bridge.attach(controller2.stream), isTrue);
        controller2.add({'event': 'page-started', 'host': 'fresh.test'});
        await Future<void>.delayed(Duration.zero);
        expect(recorded, hasLength(2));

        await bridge.detach();
        expect(bridge.isAttached, isFalse);
        expect(nativeFlags.last, isFalse);
      },
    );

    test('source-switch uses ordinal + kind enum, never raw id', () async {
      await bridge.handleEvent({
        'event': 'source-switch',
        'sourceId': 'src1',
        'targetId': 'SECRET-playlist-id',
        'kind': 'HLS',
        'sourceIndex': 3,
        'host': 'cdn.example.com',
      });
      final message = recorded.single['message'].toString();
      expect(message, contains('sourceIndex=3'));
      expect(message, contains('kind=hls'));
      expect(message, isNot(contains('SECRET')));
      expect(message, isNot(contains('targetId')));
    });

    test('detach during in-flight attach does not reattach', () async {
      final gate = Completer<bool>();
      final flags = <bool>[];
      final gated = VideoDiagnosticBridge(
        recorder: ({
          required String sourceId,
          required String feature,
          int? statusCode,
          required String message,
          String? urlPath,
          bool bypassExclusion = false,
        }) async {},
        isEnabled: () => gate.future,
        setNativeEnabled: (flag) async => flags.add(flag),
      );
      addTearDown(gated.detach);
      final controller = StreamController<Map<String, dynamic>>.broadcast();
      addTearDown(controller.close);

      final attachFuture = gated.attach(controller.stream);
      // Let the attach op start and park on the opt-in gate.
      await Future<void>.delayed(Duration.zero);
      final detachFuture = gated.detach();
      gate.complete(true);

      expect(await attachFuture, isFalse);
      await detachFuture;
      expect(gated.isAttached, isFalse);
      expect(flags, [false]);
    });

    test('older toggle does not overwrite newer toggle', () async {
      var checker = () async => false;
      final flags = <bool>[];
      final gated = VideoDiagnosticBridge(
        recorder: ({
          required String sourceId,
          required String feature,
          int? statusCode,
          required String message,
          String? urlPath,
          bool bypassExclusion = false,
        }) async {},
        isEnabled: () => checker(),
        setNativeEnabled: (flag) async => flags.add(flag),
      );
      addTearDown(gated.detach);
      final controller = StreamController<Map<String, dynamic>>.broadcast();
      addTearDown(controller.close);

      // Opted out: attach remembers the stream, subscribes to nothing.
      expect(await gated.attach(controller.stream), isFalse);
      expect(flags, [false]);

      // Two overlapping refreshes: stale one reads enabled=true,
      // the newer one reads enabled=false and must win.
      final g1 = Completer<bool>();
      final g2 = Completer<bool>();
      final pending = [g1.future, g2.future];
      var idx = 0;
      checker = () => pending[idx++];
      final r1 = gated.refreshEnabled();
      await Future<void>.delayed(Duration.zero);
      final r2 = gated.refreshEnabled();
      g1.complete(true);
      g2.complete(false);
      await Future.wait([r1, r2]);

      expect(gated.isAttached, isFalse);
      expect(flags, isNot(contains(true)));
      expect(flags.last, isFalse);
    });

    test('attach while detach queued keeps new stream subscribed', () async {
      final controller1 = StreamController<Map<String, dynamic>>.broadcast();
      final controller2 = StreamController<Map<String, dynamic>>.broadcast();
      addTearDown(controller1.close);
      addTearDown(controller2.close);
      expect(await bridge.attach(controller1.stream), isTrue);

      // Queue detach, then attach a NEW stream before either lands.
      final detachFuture = bridge.detach();
      final attachFuture = bridge.attach(controller2.stream);
      await Future.wait([detachFuture, attachFuture]);

      expect(bridge.isAttached, isTrue);
      expect(nativeFlags, contains(true));
      controller2.add({'event': 'page-started', 'host': 'fresh.test'});
      await Future<void>.delayed(Duration.zero);
      expect(recorded, hasLength(1));
      expect(recorded.single['feature'], 'video.webpage.page-started');

      // Later preference refreshes still work (stream ref preserved):
      // opting out detaches the new subscription and the native flag.
      enabled = false;
      await bridge.refreshEnabled();
      expect(bridge.isAttached, isFalse);
      expect(nativeFlags.last, isFalse);
      enabled = true;
    });

    test('refresh queued alongside detach does not resurrect', () async {
      final controller = StreamController<Map<String, dynamic>>.broadcast();
      addTearDown(controller.close);
      expect(await bridge.attach(controller.stream), isTrue);

      // detach queued, then a bare refresh (NO new attach): the
      // refresh must not preserve/resurrect the subscription.
      final detachFuture = bridge.detach();
      final refreshFuture = bridge.refreshEnabled();
      await Future.wait([detachFuture, refreshFuture]);

      expect(bridge.isAttached, isFalse);
      expect(nativeFlags.last, isFalse);
      controller.add({'event': 'page-started', 'host': 'ghost.test'});
      await Future<void>.delayed(Duration.zero);
      expect(recorded, isEmpty);

      // And a later refresh stays inert (stream ref was cleared).
      await bridge.refreshEnabled();
      expect(bridge.isAttached, isFalse);
      controller.add({'event': 'page-started', 'host': 'ghost2.test'});
      await Future<void>.delayed(Duration.zero);
      expect(recorded, isEmpty);
    });

    test('unknown events dropped', () async {
      await bridge.handleEvent({'event': 'nope', 'host': 'x.test'});
      expect(recorded, isEmpty);
    });
  });

  group('VideoDiagnosticBridge native playback (item 237)', () {
    const ref = 'aaaaaaaa-2222-4333-8444-555555555555';
    const ref2 = '66666666-7777-4888-8999-000000000000';
    late List<Map<String, dynamic>> recorded;
    late List<String> infos;
    late bool enabled;
    late VideoDiagnosticBridge bridge;

    Map<String, dynamic> nativeEvent(String event, Map<String, dynamic> extra) {
      return {
        'event': event,
        'playback': ref,
        'handoff': 'playlist',
        'attempt': 0,
        'sourceIndex': 0,
        'sourceType': 'hls',
        'scheme': 'https',
        'host': 'mikoto.iwara.tv',
        ...extra,
      };
    }

    setUp(() {
      recorded = [];
      infos = [];
      enabled = true;
      bridge = VideoDiagnosticBridge(
        recorder:
            ({
              required String sourceId,
              required String feature,
              int? statusCode,
              required String message,
              String? urlPath,
              bool bypassExclusion = false,
            }) async {
              recorded.add({
                'sourceId': sourceId,
                'feature': feature,
                'statusCode': statusCode,
                'message': message,
                'urlPath': urlPath,
                'bypassExclusion': bypassExclusion,
              });
            },
        infoLogger: infos.add,
        isEnabled: () async => enabled,
        setNativeEnabled: (_) async {},
      );
    });

    tearDown(() async => bridge.detach());

    test(
      'handoff/selected/recovery go to info only, never the DB recorder',
      () async {
        await bridge.handleEvent(nativeEvent('native-handoff', {}));
        await bridge.handleEvent(nativeEvent('native-selected', {}));
        await bridge.handleEvent(
          nativeEvent('native-recovery', {
            'recovery': 'stall_refresh',
            'url': 'https://mikoto.iwara.tv/a.m3u8?token=SECRET',
            'title': 'SECRET',
          }),
        );
        expect(recorded, isEmpty);
        expect(infos, hasLength(3));
        expect(infos[0], contains('native-handoff'));
        expect(infos[0], contains('playback=$ref'));
        expect(infos[0], contains('handoff=playlist'));
        expect(infos[2], contains('recovery=stall_refresh'));
        expect(infos.join(), isNot(contains('SECRET')));
        expect(infos.join(), isNot(contains('/a.m3u8')));
      },
    );

    test('load-error 403 recorded with bypass, stage and correlation; extras dropped', () async {
      await bridge.handleEvent(
        nativeEvent('native-load-error', {
          'stage': 'playlist',
          'statusCode': 403,
          'decision': 'load_only',
          'loadTime': 'lt1s',
          'wasCanceled': false,
          'errorMessage': 'SECRET https://x.test/?token=SECRET',
          'headers': {'Cookie': 'SECRET'},
        }),
      );
      expect(recorded, hasLength(1));
      final row = recorded.single;
      expect(row['sourceId'], 'video');
      expect(row['feature'], 'video.native.load-error');
      expect(row['statusCode'], 403);
      expect(row['bypassExclusion'], isTrue);
      expect(row['urlPath'], 'mikoto.iwara.tv');
      final message = row['message'].toString();
      expect(message, contains('playback=$ref'));
      expect(message, contains('stage=playlist'));
      expect(message, contains('status=403'));
      expect(message, contains('decision=load_only'));
      expect(message, contains('host=mikoto.iwara.tv'));
      expect(message, isNot(contains('SECRET')));
      expect(message, isNot(contains('Cookie')));
    });

    test(
      'handoff -> load -> player decision -> selected share one playback',
      () async {
        await bridge.handleEvent(nativeEvent('native-handoff', {}));
        await bridge.handleEvent(
          nativeEvent('native-load-error', {
            'stage': 'playlist',
            'statusCode': 403,
            'decision': 'load_only',
          }),
        );
        await bridge.handleEvent(
          nativeEvent('native-player-error', {
            'stage': 'playlist',
            'errorCode': 2004,
            'decision': 'next_native',
            'nextSourceIndex': 1,
          }),
        );
        await bridge.handleEvent(
          nativeEvent('native-selected', {
            'attempt': 1,
            'sourceIndex': 1,
            'host': 'hime.iwara.tv',
          }),
        );
        await bridge.handleEvent(
          nativeEvent('native-selected', {
            'attempt': 1,
            'sourceType': 'web',
            'sourceIndex': null,
            'host': null,
            'scheme': 'https',
          }),
        );
        expect(recorded, hasLength(2));
        for (final row in recorded) {
          expect(row['message'].toString(), contains('playback=$ref'));
        }
        expect(recorded[0]['feature'], 'video.native.load-error');
        expect(recorded[1]['feature'], 'video.native.player-error');
        expect(recorded[1]['statusCode'], isNull);
        final decision = recorded[1]['message'].toString();
        expect(decision, contains('decision=next_native'));
        expect(decision, contains('nextSourceIndex=1'));
        expect(decision, contains('errorCode=2004'));
        expect(decision, contains('stage=playlist'));
        // Info rows: selected #1 then web (no index).
        expect(infos, hasLength(3));
        expect(infos[1], contains('sourceIndex=1'));
        expect(infos[2], contains('sourceType=web'));
      },
    );

    test('malformed native maps emit nothing', () async {
      final bad = <Map<String, dynamic>>[
        nativeEvent('native-handoff', {'playback': 'not-a-uuid'}),
        nativeEvent('native-handoff', {
          'playback': '11111111-2222-1333-8444-555555555555',
        }),
        nativeEvent('native-handoff', {'playback': ref.toUpperCase()}),
        nativeEvent('native-load-error', {
          'stage': 'SECRET',
          'decision': 'load_only',
        }),
        nativeEvent('native-load-error', {
          'stage': 'playlist',
          'decision': 'retry',
        }),
        nativeEvent('native-player-error', {
          'stage': 'playlist',
          'decision': 'explode',
        }),
        nativeEvent('native-player-error', {
          'stage': 'playlist',
          'decision': 'terminal',
          'errorCode': 'SECRET',
        }),
        nativeEvent('native-load-error', {
          'stage': 'playlist',
          'decision': 'load_only',
          'statusCode': 99,
        }),
        nativeEvent('native-load-error', {
          'stage': 'playlist',
          'decision': 'load_only',
          'statusCode': 600,
        }),
        nativeEvent('native-load-error', {
          'stage': 'playlist',
          'decision': 'load_only',
          'statusCode': 403.5,
        }),
        nativeEvent('native-selected', {'sourceType': 'SECRET'}),
        nativeEvent('native-selected', {'attempt': -1}),
        nativeEvent('native-selected', {'sourceIndex': '0'}),
        nativeEvent('native-handoff', {'handoff': 'SECRET'}),
        nativeEvent('native-handoff', {'host': 'evil.example.com'}),
        nativeEvent('native-handoff', {'host': 'mikoto.iwara.tv.evil.test'}),
        nativeEvent('native-handoff', {'scheme': 'SECRET'}),
        nativeEvent('native-recovery', {'recovery': 'SECRET'}),
        nativeEvent('native-load-error', {
          'stage': 'playlist',
          'decision': 'load_only',
          'loadTime': 'soon',
        }),
        nativeEvent('native-load-error', {
          'stage': 'playlist',
          'decision': 'load_only',
          'wasCanceled': 'yes',
        }),
        nativeEvent('native-handoff', {'attempt': 999999}),
      ];
      for (final event in bad) {
        await bridge.handleEvent(event);
      }
      expect(recorded, isEmpty);
      expect(infos, isEmpty);
    });

    test(
      'native budgets are per-group and independent of legacy/web',
      () async {
        // Exhaust load-error budget (8) with distinct dedupe keys.
        for (var i = 0; i < 10; i++) {
          await bridge.handleEvent(
            nativeEvent('native-load-error', {
              'stage': i.isEven ? 'playlist' : 'segment',
              'statusCode': 403,
              'decision': 'load_only',
              'attempt': i,
            }),
          );
        }
        expect(recorded, hasLength(8));
        // Decision budget untouched by load exhaustion.
        await bridge.handleEvent(
          nativeEvent('native-player-error', {
            'stage': 'other',
            'decision': 'terminal',
            'errorCode': 2004,
          }),
        );
        expect(recorded, hasLength(9));
        expect(recorded.last['feature'], 'video.native.player-error');
        // Legacy web launch must not reset the native budget: a repeat of a
        // retained load-error key stays deduped/capped.
        await bridge.handleEvent({
          'event': 'launch',
          'host': 'cdn.example.com',
        });
        recorded.clear();
        infos.clear();
        await bridge.handleEvent(
          nativeEvent('native-load-error', {
            'stage': 'playlist',
            'statusCode': 403,
            'decision': 'load_only',
            'attempt': 0,
          }),
        );
        expect(recorded, isEmpty);
        // A new playback reference resets native budgets.
        await bridge.handleEvent(
          nativeEvent('native-load-error', {
            'playback': ref2,
            'stage': 'playlist',
            'statusCode': 403,
            'decision': 'load_only',
          }),
        );
        expect(recorded, hasLength(1));
        expect(
          recorded.single['message'].toString(),
          contains('playback=$ref2'),
        );
      },
    );

    test('identical native repeats deduped within a playback', () async {
      final event = nativeEvent('native-load-error', {
        'stage': 'playlist',
        'statusCode': 403,
        'decision': 'load_only',
      });
      await bridge.handleEvent(event);
      await bridge.handleEvent(event);
      expect(recorded, hasLength(1));
    });

    test(
      'opt-out drops native events; pending check invalidated by detach',
      () async {
        enabled = false;
        await bridge.handleEvent(nativeEvent('native-handoff', {}));
        expect(infos, isEmpty);
        expect(recorded, isEmpty);

        final gate = Completer<bool>();
        final gatedInfos = <String>[];
        final gated = VideoDiagnosticBridge(
          recorder: ({
            required String sourceId,
            required String feature,
            int? statusCode,
            required String message,
            String? urlPath,
            bool bypassExclusion = false,
          }) async {},
          infoLogger: gatedInfos.add,
          isEnabled: () => gate.future,
          setNativeEnabled: (_) async {},
        );
        addTearDown(gated.detach);
        final pending = gated.handleEvent(nativeEvent('native-handoff', {}));
        await Future<void>.delayed(Duration.zero);
        await gated.detach();
        gate.complete(true);
        await pending;
        expect(gatedInfos, isEmpty);
      },
    );

    test(
      'stale playback arrival does not emit after newer playback marked',
      () async {
        final gate = Completer<bool>();
        final gatedInfos = <String>[];
        var first = true;
        final gated = VideoDiagnosticBridge(
          recorder: ({
            required String sourceId,
            required String feature,
            int? statusCode,
            required String message,
            String? urlPath,
            bool bypassExclusion = false,
          }) async {},
          infoLogger: gatedInfos.add,
          isEnabled: () {
            if (first) {
              first = false;
              return gate.future;
            }
            return Future.value(true);
          },
          setNativeEnabled: (_) async {},
        );
        addTearDown(gated.detach);
        // Park ref event on the enabled gate, then a newer playback arrives
        // and completes: the parked older event must drop on recheck.
        final pending = gated.handleEvent(nativeEvent('native-handoff', {}));
        await Future<void>.delayed(Duration.zero);
        await gated.handleEvent(
          nativeEvent('native-handoff', {'playback': ref2}),
        );
        gate.complete(true);
        await pending;
        expect(gatedInfos, hasLength(1));
        expect(gatedInfos.single, contains('playback=$ref2'));
      },
    );
  });
}
