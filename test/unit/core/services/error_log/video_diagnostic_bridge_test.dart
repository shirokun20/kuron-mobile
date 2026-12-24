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
}
